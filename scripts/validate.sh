#!/usr/bin/env bash
# Jeffy repo validation: shell syntax (bash -n) for the installer and the Stop
# hook, skill frontmatter, referenced paths, governance markers in the jeffy
# skill, a de-echo guard that keeps literal promise tags out of the skill,
# sandboxed runtime runs of both installers that assert the skills land and
# the hook gets registered, and a behavioral pass over the Stop hook itself
# (re-feed, budget exhaustion, promise, foreign session). Optional passes that
# skip cleanly when their tool is absent: install.ps1 syntax and runtime
# (PowerShell), the jq-dependent hook behavior pass, and a shellcheck lint of
# the shell scripts. Core is dependency-free (bash and coreutils). Run from
# anywhere.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root" || exit 1

fail=0
ok_n=0
skip_n=0
skipped=""
pass() { echo "[OK] $1"; ok_n=$((ok_n + 1)); }
fault() { echo "[FAIL] $1"; fail=1; }
# A skipped check is not a passed one, and the closing line has to say so.
# Skips are printed where they happen and reprinted in the summary, because a
# run that ends "All checks passed." after scrolling a skip past the reader is
# telling the truth about what it ran and the wrong thing about what it covered.
skip() { echo "[SKIP] $1"; skip_n=$((skip_n + 1)); skipped="$skipped$1
"; }

# Interrupt safety: the runtime checks (8 and 9) build mktemp sandboxes; an
# aborted run must not leak them.
rt_tmp=""; pr_tmp=""; hb_tmp=""; v_tmp=""
trap 'rm -rf ${rt_tmp:+"$rt_tmp"} ${pr_tmp:+"$pr_tmp"} ${hb_tmp:+"$hb_tmp"} ${k4_tmp:+"$k4_tmp"} ${v_tmp:+"$v_tmp"}' EXIT

# 1. The shell entry points parse cleanly. Parser stderr is shown on failure
#    so the [FAIL] names the offending line.
for sh_src in install.sh skills/jeffy/hooks/stop-hook.sh skills/jeffy/hooks/lib/run-probe.sh; do
  if bash_err="$(bash -n "$sh_src" 2>&1)"; then
    pass "$sh_src parses (bash -n)"
  else
    echo "$bash_err"
    fault "$sh_src has a syntax error (bash -n)"
  fi
done

# 1b. The executable entry points ship with their exec bit committed. Windows
#     working trees hide mode bits (core.fileMode=false), so this reads the git
#     index, not the filesystem: 100644 here means every Linux and Mac clone
#     fails the README's ./install.sh with Permission denied. Skips cleanly
#     outside a git checkout (release tarballs).
#     X1: the list of entry points was hand-typed at three while the shipped
#     text told a run to execute two further scripts by bare path, and both
#     were committed 100644 - following the iteration prompt returned 126,
#     and nothing here could see it because the scripts it named were not on
#     the list. The set is derived now: every .sh the engine ships under
#     skills/ plus the two root entry points. A library added later is then
#     covered by the property rather than by whoever remembers to extend a
#     list, which is the same remedy check 5 already carries rather than the
#     same defect: S1 derived that check's shellcheck file list from the tree
#     in run 102989a0 and the comment at that site records it by ID, so
#     neither list is typed now. An empty derivation faults rather than
#     passing silently.
if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
  exec_set="$(git ls-files -- skills install.sh scripts/validate.sh | grep '\.sh$' | sort -u)"
  if [ -z "$exec_set" ]; then
    fault "the exec-bit derivation returned no file, so no shipped script's mode was compared"
  fi
  while IFS= read -r exec_src; do
    [ -n "$exec_src" ] || continue
    mode="$(git ls-files -s "$exec_src" 2>/dev/null | awk '{print $1}')"
    if [ "$mode" = "100755" ]; then
      pass "$exec_src carries the exec bit in the git index (100755)"
    elif [ -z "$mode" ]; then
      fault "$exec_src is not in the git index"
    else
      fault "$exec_src committed without exec bit ($mode): ./install.sh breaks on Linux and Mac, and a shipped instruction naming it by bare path exits 126"
    fi
  done <<EOF
$exec_set
EOF
else
  skip "exec-bit checks (not a git checkout)"
fi

# 2. Every skill carries name: and description: frontmatter.
for skill in skills/*/SKILL.md; do
  if [ ! -f "$skill" ]; then
    fault "expected skill file missing: $skill"
    continue
  fi
  if grep -qE '^name:[[:space:]]*[^[:space:]]' "$skill" \
     && grep -qE '^description:[[:space:]]*[^[:space:]]' "$skill"; then
    pass "$skill has name and description frontmatter"
  else
    fault "$skill is missing name: or description: frontmatter"
  fi
done

# 3. Skill paths the README, installers, and SKILL.md reference must exist.
for required in skills/jeffy/SKILL.md skills/cancel-jeffy/SKILL.md \
  skills/jeffy/references/plan-default.md \
  skills/jeffy/references/backlog-default.md \
  skills/jeffy/references/journal-default.md \
  skills/jeffy/references/iteration-prompt.txt \
  skills/jeffy/references/plan-highs.md \
  skills/jeffy/references/backlog-highs.md \
  skills/jeffy/references/iteration-prompt-highs.txt \
  skills/jeffy/hooks/stop-hook.sh \
  skills/jeffy/hooks/lib/run-probe.sh; do
  if [ -f "$required" ]; then
    pass "referenced path exists: $required"
  else
    fault "referenced path missing: $required"
  fi
done

# 4. install.ps1 parses, when a PowerShell interpreter is available. Optional:
#    hosts without pwsh/powershell (most Linux CI) skip this cleanly, so the
#    check stays dependency-free.
ps=""
# JEFFY_PS pins the interpreter (CI uses it to force Windows PowerShell 5.1
# coverage on the windows runner, where pwsh would otherwise win detection).
# The pin fails closed: a JEFFY_PS naming a missing interpreter is a fault,
# not a silent fallback, so the CI job cannot go green without its coverage.
if [ -n "${JEFFY_PS:-}" ]; then
  if command -v "$JEFFY_PS" >/dev/null 2>&1; then
    ps="$JEFFY_PS"
  else
    fault "JEFFY_PS=$JEFFY_PS requested but not found on PATH (pin fails closed)"
  fi
elif command -v pwsh >/dev/null 2>&1; then
  ps=pwsh
elif command -v powershell >/dev/null 2>&1; then
  ps=powershell
fi
if [ -n "$ps" ]; then
  ps1_path="$repo_root/install.ps1"
  command -v cygpath >/dev/null 2>&1 && ps1_path="$(cygpath -w "$repo_root/install.ps1")"
  export JEFFY_PS1_PATH="$ps1_path"
  # Single quotes are intentional: this is PowerShell source, not shell, and must not expand.
  # shellcheck disable=SC2016
  ps_parse='$e=$null; $null=[System.Management.Automation.Language.Parser]::ParseFile($env:JEFFY_PS1_PATH,[ref]$null,[ref]$e); if ($e -and $e.Count -gt 0) { $e | ForEach-Object { [Console]::Error.WriteLine($_.Message) }; exit 1 }; exit 0'
  if ps_err="$("$ps" -NoProfile -NonInteractive -Command "$ps_parse" 2>&1)"; then
    pass "install.ps1 parses ($ps)"
  else
    [ -n "$ps_err" ] && echo "$ps_err"
    fault "install.ps1 has a syntax error ($ps)"
  fi
  unset JEFFY_PS1_PATH
else
  skip "install.ps1 parse check (no pwsh or powershell on PATH)"
fi

# 5. shellcheck lint of the shell scripts, when shellcheck is available. Optional
#    for a contributor: a clone without shellcheck skips cleanly, and bash -n
#    (check 1) is parse-only, so it misses what shellcheck catches (unquoted
#    expansions, unreachable code). Not optional in the maintainer tree, which
#    is where releases are cut: this lint rides the Linux CI leg, so a skip here
#    means the first machine to run it is a machine the push has already reached.
#    That has shipped a shellcheck-only breakage twice. CHANGELOG.md marks the
#    maintainer tree, the same predicate the pairing and count checks use.
if command -v shellcheck >/dev/null 2>&1; then
  # The file list is derived from the tree, never typed. A typed list drifts on
  # every addition and already had: 1.13.0 added hooks/lib/quiet-verify.sh and
  # hooks/lib/detect-sandbox.sh together and only the first reached this line,
  # leaving shipped runtime the launcher executes at every launch outside the
  # only linter this project runs, alongside scripts/jeffy-stats.sh. evals/ is
  # excluded on purpose: a published receipt's oracle is its own target, and
  # editing one to satisfy a lint here would break the receipt's claim. An
  # empty derivation is reported as a skip rather than passed over, because a
  # lint that ran over nothing is not a clean lint. (S1)
  # Read NUL-delimited into an array rather than splitting a string on
  # whitespace: a tracked script whose name carries a space or a glob
  # character would otherwise reach shellcheck as two paths that do not
  # exist, or as whatever the glob happened to match. That is the same
  # idiom the evaluator-artifact walk already uses, and bringing this site
  # into line with it is what AC1 closed. `read -d ''` and `+=` are bash
  # 3.2 constructs, so this does not raise the interpreter floor the way
  # mapfile would. (AC1)
  sc_files=()
  if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
    while IFS= read -r -d '' sc_f; do
      case "$sc_f" in evals/*) continue ;; esac
      sc_files+=("$sc_f")
    done < <(git ls-files -z '*.sh')
  fi
  sc_n="${#sc_files[@]}"
  if [ "$sc_n" -eq 0 ]; then
    skip "shellcheck lint (not a git checkout, so the file list cannot be derived)"
  else
    if shellcheck -x "${sc_files[@]}"; then
      pass "shell scripts lint clean (shellcheck, $sc_n files derived from the tree)"
    else
      fault "shellcheck reported issues (see output above)"
    fi
  fi
elif [ -f CHANGELOG.md ]; then
  fault "shellcheck is not on PATH, and this is the maintainer tree releases are cut from - a skip here is a lint that first runs in CI, after the push"
else
  skip "shellcheck lint (shellcheck not on PATH)"
fi

# 5b. ruff lint of the Python sources, when ruff is available. A clone without
#     ruff skips cleanly; the Linux CI leg installs it, so the lint cannot skip
#     there. evals/ is excluded in pyproject.toml for the reason check 5 gives:
#     a published receipt's files are not edited to satisfy a lint here.
#     --no-cache keeps the run from leaving a .ruff_cache directory in the tree.
if command -v ruff >/dev/null 2>&1; then
  if ruff check --no-cache .; then
    pass "Python sources lint clean (ruff)"
  else
    fault "ruff reported issues (see output above)"
  fi
else
  skip "ruff lint (ruff not on PATH)"
fi

# 6. The jeffy skill's convergence-governance blocks survive edits: every
#    marker below must appear in the skill file that now carries that block
#    (the templates and iteration prompt live under skills/jeffy/references).
#    Guards the operating envelope, settled-classes ledger, ratchet,
#    checkpoint, verify gate, promise discipline, and the rest of the prompt
#    discipline against a silent regression in a future edit. The hook and
#    SKILL.md carry lists of their own, for the strings the reference text
#    teaches the model to read and the launcher check nothing else asserts.
#    Dependency-free (grep).
gm_missing=0
check_markers() {
  local file="$1"
  shift
  for marker in "$@"; do
    if ! grep -qF -- "$marker" "$file"; then
      fault "governance marker missing from $file: $marker"
      gm_missing=1
    fi
  done
}
check_markers skills/jeffy/references/plan-default.md \
  "## Operating envelope" \
  "judge by the consequence a user of the shipped product meets" \
  "Severity ceiling by class:" \
  "a documented promise the code does not keep" \
  "everything a user of the shipped product never meets" \
  "observed failing on" \
  "then unswept or stale Surface inventory rows, then open Medium" \
  "never the mapping of unswept surface" \
  "in-envelope" \
  "Convergence ratchet:" \
  "(repoints <old hash>, tree unchanged)" \
  "must be reachable from HEAD" \
  "Three-strike rule:" \
  "one structural task" \
  "## Verify command" \
  "Command: " \
  "Oracle class: " \
  "Environment fingerprint: " \
  "bare assertion that nothing is excluded" \
  "## Lessons" \
  "leaves no High and no Medium behind" \
  "run report" \
  "adversarial evaluator gate" \
  "the only sub-agent review this Method authorizes" \
  "strong enough to fail" \
  "stops auditing for the rest of the run" \
  "a reduction is new code" \
  "## Surface inventory" \
  "silence, not cleanliness" \
  "lists no unswept row" \
  "a correctness check, not a liveness check" \
  "a comparable amount of surface" \
  "including underscore-private modules" \
  "every documented parameter" \
  "- [~] <surface>: unreachable on this host" \
  "cost: exceeds one iteration" \
  ".jeffy/probes/" \
  "scope line names the enumeration command" \
  "recording its second occurrence is marked" \
  "re-invoked at the declaration" \
  "files its findings and the run continues" \
  "gate findings closed, declaration deferred" \
  "it enters gate salvage" \
  ".jeffy/evaluator/<run-id>-<n>.md" \
  "reads the highest ordinal on record" \
  "committed and unmodified" \
  "and ends blocked" \
  "one convergence shape is legal and only one" \
  "a fix after a PASS invalidates the PASS" \
  "(<Severity>, <class>, <dimension>)" \
  "one glob per line" \
  "run at least one test module in isolation" \
  "provoking a failure at every step" \
  "re-executes the claims it invalidates" \
  "write a line number into a state file"
check_markers skills/jeffy/references/backlog-default.md \
  "## Proposed" \
  "unswept Surface inventory rows above every open Low" \
  "## Settled classes" \
  "## Converged" \
  "(repoints <old hash>, tree unchanged)" \
  "reachable from HEAD" \
  "(<Severity>, <class>, <dimension>)"
# Rotation must append. "Move all but the last 10 entries to JOURNAL-archive.md"
# reads as "write the archive" to a model that has never seen one, and the
# second rotation of a long run then destroys everything the first preserved -
# observed on bukosabino/ta, where 18 entries went and nothing noticed, because
# the live journal looks healthy afterwards.
check_markers skills/jeffy/references/journal-default.md \
  "Append-only." \
  "never overwriting it" \
  "so two runs in one session are told apart" \
  "or AUDIT or SWEEP or EVALUATOR or RATCHET"
check_markers skills/jeffy/references/iteration-prompt.txt \
  "your scope is what this run found and says it fixed, nothing wider" \
  "confirm it failed there" \
  "do not audit the project for findings of your own" \
  "names what a user of the shipped product meets" \
  "Salvage first:" \
  "ignoring any path under .jeffy/metrics/, which the Stop hook writes after every checkpoint" \
  "To declare convergence, and only then, output the run report" \
  "the promise is the declaration and never the way a turn or a run ends" \
  "then unswept or stale Surface inventory rows, then open Medium" \
  "never the mapping of unswept surface" \
  "Ratchet next:" \
  "(repoints <old hash>, tree unchanged)" \
  "A Converged line is never edited" \
  "Verify gate:" \
  "Severity discipline:" \
  "Backlog discipline:" \
  "bring the standing claims current in this same iteration" \
  "the currency set is that form itself, never a fixed list" \
  "run skills/jeffy/hooks/lib/check-claims.sh and resolve every MISMATCH" \
  "are the two things it reports as pending rather than refuses" \
  "enumerated by: <command>" \
  "each through the installed run-probe.sh" \
  "land before the re-invocation, never in the checkpoint edit after it" \
  "spend this final iteration on the closing full audit instead" \
  "a rationale contradicted by a written line in the state files is void" \
  "states in one line what distinguishes it" \
  "artifact-producing channels by command" \
  "observed failing on" \
  "Stall check:" \
  "the harness-written .claude/jeffy-loop.local.md and .claude/settings.local.json, and no BACKLOG.md item changed state" \
  "no Surface inventory row changed state" \
  "QUIET-VERIFY-ONLY" \
  "added, removed, edited, or moved between sections" \
  "for at most three consecutive iterations" \
  "Checkpoint:" \
  "Lessons:" \
  "Run report:" \
  "lists each carried Low by ID" \
  "wrapped in promise XML tags" \
  "Evaluator gate:" \
  "Evaluator: PASS" \
  "at most 2 evaluator invocations per run" \
  "files its findings and the run continues" \
  "blocked - N gate findings closed, declaration deferred" \
  "it enters gate salvage" \
  "never overwriting it" \
  "so two runs in one session are told apart" \
  "Closeout:" \
  "Surface inventory" \
  "Change discipline:" \
  "rows swept of rows total" \
  "never only run-without-crash probes" \
  "newly exposed rather than introduced" \
  "whose value changes nothing" \
  "Oracle class names what the command actually grades" \
  "bare assertion that nothing is excluded" \
  "Run the gate while its verdict can still be answered:" \
  "One transaction closes the run:" \
  "copy the fixed files aside" \
  "or a test run through head or tail" \
  "or AUDIT or SWEEP or EVALUATOR or RATCHET" \
  ".jeffy/probes/" \
  "never run an audit inside it" \
  "One convergence shape is legal inside the window and only one" \
  "write the artifact .jeffy/evaluator/<run-id>-<n>.md" \
  "where n is the invocation ordinal you were told" \
  "reads the highest invocation ordinal on record" \
  "opening with one line naming that run-id, that ordinal, and the iteration i of N that invoked you" \
  "never fixed inside the convergence sequence" \
  "the combination is for when the budget forces it" \
  "end the run under the hard blocker rule and never declare" \
  "Battery ownership:" \
  "provoking a failure at every step" \
  "re-executes the claims it invalidates" \
  "write a line number into a state file"
# 1.19.1: a sed program in the hook or its libraries never uses the GNU-only
# `\|` alternation. BSD sed on macOS reads it literally, so 1.19.0's severity
# ceiling never fired there while Linux and Windows passed; shellcheck does
# not see sed dialects. Derived from the text: any `sed` invocation whose
# program carries a backslash-pipe is refused; `sed -E` with `(a|b)` is the
# portable form.
gnu_alt="$(grep -nE 'sed[^#]*\\[|]' skills/jeffy/hooks/stop-hook.sh skills/jeffy/hooks/lib/*.sh 2>/dev/null | head -n 1)"
if [ -z "$gnu_alt" ]; then
  pass "no sed program in the hook or its libraries uses the GNU-only backslash-pipe alternation (1.19.1: BSD sed reads it literally)"
else
  fault "sed program uses GNU-only backslash-pipe alternation, which BSD sed reads literally: ${gnu_alt:0:140}"
fi
check_markers skills/jeffy/hooks/stop-hook.sh \
  "jeffy_severity_class_violation() {" \
  "sv_v=\"\$(jeffy_severity_class_violation" \
  "jeffy_readme_measurements_violation"
check_markers skills/jeffy/references/iteration-prompt.txt \
  "never a REJECT reason by itself" \
  "defects in the product or in the claims the declaration rests on"
# 1.27.0: the prompt says what the hook does with a blocked High or Medium.
check_markers skills/jeffy/references/iteration-prompt.txt \
  "the class ceiling reads no line deleted or marked [b]" \
  "a High or Medium marked [b] blocks as an open one does and its exits are a fix or a Declined entry with its Derivation"
check_markers skills/jeffy/references/iteration-prompt-highs.txt \
  "the class ceiling reads no line deleted or marked [b]" \
  "a High marked [b] blocks as an open one does and its exits are a fix or a Declined entry with its Derivation"
# Once in each prompt: check_markers reads presence, and a fold that pasted the
# clause twice would pass it.
for gm_prompt in iteration-prompt.txt iteration-prompt-highs.txt; do
  gm_n="$(grep -o 'marked \[b\] blocks as an open one does and its exits' "skills/jeffy/references/$gm_prompt" | grep -c .)"
  if [ "$gm_n" -ne 1 ]; then
    fault "the blocked-task clause appears $gm_n times in $gm_prompt, not once"
    gm_missing=1
  fi
done
# The hook's two named notes. The model is taught to read both by name - the
# run-state arithmetic on every re-feed, the one-time closing extension at the
# budget boundary - so the names are an interface, not internal wording, and
# Phase 2 shipped them pinned by nothing but the behavior fixtures that write
# them.
check_markers skills/jeffy/hooks/stop-hook.sh \
  "added, removed, edited, or moved between sections" \
  "RUN STATE" \
  "CLOSING EXTENSION" \
  "CORRECTIVE" \
  "JEFFY_VERSION" \
  "refilled inside the closing extension" \
  "VERIFY COUNT" \
  "jeffy_declaration_certified" \
  "jeffy_claims_form_violation"
check_markers skills/jeffy/references/plan-default.md \
  "Verify count:"
check_markers skills/jeffy/references/backlog-default.md \
  "certifies nothing and the next run audits rather than ratchets"
check_markers skills/jeffy/hooks/lib/quiet-verify.sh \
  "verify-last.json"
check_markers skills/jeffy/hooks/stop-hook.sh \
  "log.showSignature=false"
# The no-push and revert rules live in the prompts and templates only, no hook
# enforces them, so an inverted sentence would otherwise pass this whole suite.
for gm_prompt in iteration-prompt.txt iteration-prompt-highs.txt; do
  check_markers "skills/jeffy/references/$gm_prompt" \
    "never push and never create branches" \
    "revert the working tree to the last jeffy checkpoint"
done
for gm_plan in plan-default.md plan-highs.md; do
  check_markers "skills/jeffy/references/$gm_plan" \
    "never push, never create branches, and never rewrite"
done
check_markers skills/jeffy/hooks/lib/check-claims.sh \
  "expect <value> :: <command>" \
  "MISMATCH"
check_markers skills/jeffy/hooks/lib/run-probe.sh \
  "gtimeout" \
  "wall ceiling unavailable"
check_markers skills/jeffy/hooks/stop-hook.sh \
  "jeffy_stated_counts_violation"
check_markers skills/jeffy/hooks/lib/check-claims.sh \
  "PLAN:"
check_markers skills/jeffy/references/plan-default.md \
  "returns <count>"
check_markers skills/jeffy/references/iteration-prompt.txt \
  "Stated counts table" \
  "run the installed Stop hook in lint mode"
# The launch-time lint is the whole malformed-Verify-command class caught at
# zero iteration cost: the hook's parser runs only on the convergence branch,
# so without this check a line written at launch waits a whole run to fire.
# Its placeholder exemption is pinned too: the bootstrapped PLAN.md ships
# `Command: <first audit fills this in>`, which no sanitation makes parse, so
# a lint that reads the template's own line as a defect hard-stops every
# relaunch whose first iteration was interrupted before the audit filled it.
# Single quotes on the base_head marker are intentional: it pins a literal
# command-substitution line in the launch heredoc and must not expand here.
# shellcheck disable=SC2016
check_markers skills/jeffy/SKILL.md \
  "\`--max-time <duration>\` sets \`max_wall_clock_seconds\`" \
  "runs it in lint mode before every gate invocation" \
  "Budget echo: print one line" \
  "Verify command lint:" \
  "nor an unfilled \`<...>\` placeholder" \
  "a pager or truncator" \
  "core.autocrlf false" \
  "show-toplevel" \
  "Nested Jeffy project:" \
  "mode \`120000\`" \
  "Mode guard:" \
  "Enhance mode was removed in v1.11.0" \
  'base_head: $(git -C ' \
  "the Stop hook uses it to tell a genuine convergence ratchet" \
  "compare that file with the installed one byte for byte"
# 1.22.0 (P0-11): High-hunt mode. The launcher documents the flag, the state
# key and the mode guard in both directions; the two hunt templates carry the
# sections the hook reads; the hunt prompt is the standard prompt with the
# convergence machinery deleted (derived by deletion so every shared sentence
# stays byte-identical), so what it must still carry and what it must no
# longer carry are both asserted by name.
check_markers skills/jeffy/SKILL.md \
  "\`--highs\`" \
  "mode: highs" \
  "JEFFY HUNT COMPLETE" \
  "plan-highs.md" \
  "backlog-highs.md" \
  "iteration-prompt-highs.txt" \
  "High-hunt" \
  "a launch without \`--highs\` over a PLAN.md whose first Mode word is High-hunt refuses"
check_markers skills/jeffy/references/plan-highs.md \
  "## Mode" \
  "High-hunt." \
  "## Operating envelope" \
  "## Surface inventory" \
  "a hunt does not sweep rows and never flips one" \
  "- [~] <surface>: unreachable on this host" \
  "a correctness check, not a liveness check" \
  "observed failing on" \
  "every documented parameter" \
  "## Verify command" \
  "Command: " \
  "Oracle class: " \
  "Environment fingerprint: " \
  "Verify count:" \
  "returns <count>" \
  "## Method" \
  "judge by the consequence a user of the shipped product meets" \
  "Severity ceiling by class:" \
  "a documented promise the code does not keep" \
  "everything a user of the shipped product never meets" \
  "Noted, not filed:" \
  "Highs only" \
  "strong enough to fail" \
  "a reduction is new code" \
  "Three-strike rule:" \
  "no sub-agent review at all" \
  "## Lessons" \
  "## Definition of done" \
  "takes status hunted" \
  "Hunted: <full commit hash> - <date> - <k> Highs closed" \
  "(repoints <old hash>, tree unchanged)" \
  "must be reachable from HEAD" \
  "A hunt is not a convergence"
check_markers skills/jeffy/references/backlog-highs.md \
  "## Now" \
  "## Proposed" \
  "## Declined" \
  "## Hunted" \
  "Highs only" \
  "(High, <class>, <dimension>)" \
  "Noted, not filed:" \
  "Derivation: <command>" \
  "Hunted: <full commit hash> - <date> - <k> Highs closed" \
  "(repoints <old hash>, tree unchanged)" \
  "reachable from HEAD" \
  "A hunt is not a convergence"
check_markers skills/jeffy/references/iteration-prompt-highs.txt \
  "JEFFY HUNT COMPLETE" \
  "Hunted: <full commit hash> - <date> - <k> Highs closed" \
  "(repoints <old hash>, tree unchanged)" \
  "Noted, not filed:" \
  "status is one of done, blocked, audit, hunted, salvage, rotation" \
  "task-id or AUDIT or WRAPUP or SALVAGE or ROTATION" \
  "file only Highs, worst first" \
  "the top open High, never batch" \
  "a hunt never sweeps a row and never flips one" \
  "Closing rule: the hunt is complete only when" \
  "takes status hunted" \
  "refuses a close whose last AUDIT entry carries no resolvable Checkpoint" \
  "Salvage first:" \
  "ignoring any path under .jeffy/metrics/, which the Stop hook writes after every checkpoint" \
  "Verify gate:" \
  "QUIET-VERIFY-ONLY" \
  "newly exposed rather than introduced" \
  "Severity discipline:" \
  "a rationale contradicted by a written line in the state files is void" \
  "Backlog discipline:" \
  "Derivation: <command>" \
  "Checkpoint:" \
  "Stall check:" \
  "the harness-written .claude/jeffy-loop.local.md and .claude/settings.local.json, and no BACKLOG.md item changed state" \
  "added, removed, edited, or moved between sections" \
  "for at most three consecutive iterations" \
  "Change discipline:" \
  "Lessons:" \
  "Run report:" \
  "Battery ownership:" \
  "each through the installed run-probe.sh" \
  "run skills/jeffy/hooks/lib/check-claims.sh and resolve every MISMATCH" \
  "run the installed Stop hook in lint mode" \
  "never only run-without-crash probes" \
  "observed failing on" \
  "whose value changes nothing" \
  "Oracle class names what the command actually grades" \
  "bare assertion that nothing is excluded" \
  "the promise is the declaration and never the way a turn or a run ends" \
  "wrapped in promise XML tags"
hunt_prompt=skills/jeffy/references/iteration-prompt-highs.txt
if [ -f "$hunt_prompt" ]; then
  hunt_left=""
  for hunt_bad in "JEFFY CONVERGED" "Converged" "converge" "evaluator" "Evaluator" "EVALUATOR" "RATCHET" "ratchet" "SWEEP" "unswept" "extension" "Closeout" "closeout" "one-transaction" "one transaction" "gate salvage" "Settled" "carried Low" "Scoped mode" "Improvement mode"; do
    if grep -qF -- "$hunt_bad" "$hunt_prompt"; then hunt_left="$hunt_left [$hunt_bad]"; fi
  done
  if [ -z "$hunt_left" ]; then
    pass "$hunt_prompt carries none of the convergence machinery (ratchet, sweep, evaluator gate, closeout, extension, Converged line)"
  else
    fault "$hunt_prompt still carries convergence machinery:$hunt_left"
  fi
fi
if [ "$gm_missing" -eq 0 ]; then
  pass "jeffy skill files carry all governance markers"
fi

# H2. quiet-verify: the loop's verify gate is bounded, and the bound is shared.
#     A green suite prints its whole passing output into the window every
#     iteration - the engine's own validator is 226 lines of OK - in a session
#     where context already accumulates. The wrapper makes success silent and
#     failure bounded. Two things this checks beyond the contract itself: that
#     silence did not delete the verify count journals and receipts quote (the
#     summary passthrough), and that the hook and the wrapper resolve the
#     timeout through ONE function, because a second copy of that ladder would
#     drift from the bound the converged stop enforces. (P1-50)
qv_sh=skills/jeffy/hooks/lib/quiet-verify.sh
if [ ! -f "$qv_sh" ]; then
  fault "the verify wrapper $qv_sh is missing; the iteration prompt sends every verify through it"
elif ! bash -n "$qv_sh" 2>/dev/null; then
  fault "the verify wrapper does not parse"
else
  qv_tmp="$(mktemp -d)"
  qv_plan="$qv_tmp/PLAN.md"
  qv_bad=0
  # The wrapper reads its labelled lines from the ## Verify command section
  # only, as the hook does (P1-59), so every case writes the heading first.
  qv_case() { { printf '## Verify command\n'; printf '%s\n' "$@"; } > "$qv_plan"; }

  qv_case 'Command: true' 'Oracle class: deterministic'
  qv_out="$(bash "$qv_sh" "$qv_plan" "$qv_tmp" 2>"$qv_tmp/err")"
  qv_rc=$?
  if [ -n "$qv_out" ] || [ "$qv_rc" -ne 0 ] || ! grep -q '^verify: green (' "$qv_tmp/err"; then
    qv_bad=1; echo "  green: stdout=[$qv_out] rc=$qv_rc err=[$(cat "$qv_tmp/err")]"
  fi

  qv_case 'Command: bash -c "seq 1 5000; exit 1"' 'Oracle class: deterministic'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >"$qv_tmp/out" 2>"$qv_tmp/err"
  qv_rc=$?
  qv_lines="$(wc -l < "$qv_tmp/err" | tr -d ' ')"
  if [ "$qv_rc" -eq 0 ] || [ -s "$qv_tmp/out" ] || [ "$qv_lines" -gt 85 ]; then
    qv_bad=1; echo "  red: rc=$qv_rc stdout_bytes=$(wc -c < "$qv_tmp/out") err_lines=$qv_lines"
  fi

  qv_case 'Command: bash -c "seq 1 5000; exit 1"' 'Oracle class: deterministic' 'Verify output budget: 10'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" 2>"$qv_tmp/err" >/dev/null
  qv_lines="$(wc -l < "$qv_tmp/err" | tr -d ' ')"
  if [ "$qv_lines" -gt 15 ]; then
    qv_bad=1; echo "  budget ignored: err_lines=$qv_lines against a budget of 10"
  fi

  # The passthrough is not a nicety: without it the journal grammar loses a
  # field the published corpus already uses.
  qv_case 'Command: bash -c "echo 226 OK, 0 FAIL"' 'Oracle class: deterministic' 'Verify summary pattern: [0-9]+ OK'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" 2>"$qv_tmp/err" >/dev/null
  if ! grep -q '226 OK' "$qv_tmp/err"; then
    qv_bad=1; echo "  summary not surfaced on green: [$(cat "$qv_tmp/err")]"
  fi

  qv_case 'Command: true' 'Environment fingerprint: linux'
  if bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  half-migrated PLAN.md accepted with no Oracle class"
  elif ! grep -q 'oracle class not declared' "$qv_tmp/err"; then
    qv_bad=1; echo "  oracle refusal did not name itself: [$(cat "$qv_tmp/err")]"
  fi

  # Never stricter than the converged stop: a PLAN.md carrying neither line
  # predates the rule and still runs, with a note.
  qv_case 'Command: true'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  pre-1.8.0 PLAN.md refused, which is stricter than the converged stop"
  fi

  # A fresh project still carrying the template placeholder: executing it
  # yields a shell syntax error, which this wrapper would otherwise report as
  # a failed suite - reading exactly like the project being broken, the one
  # thing it must never say when it is not true.
  qv_case 'Command: <first audit fills this in>' 'Oracle class: deterministic'
  if bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  template placeholder was executed as a command"
  elif ! grep -q 'template placeholder' "$qv_tmp/err"; then
    qv_bad=1; echo "  placeholder refusal did not name itself: [$(cat "$qv_tmp/err")]"
  fi

  # ...and the guard is anchored, so a real command is not mistaken for one.
  # Unanchored it read any `<` before a `>` as unfilled, which refused a
  # command carrying a redirect pair at exit 2 with the wrong cause named -
  # every iteration, while the converged stop ran the same line without
  # complaint. Both directions are pinned: the placeholder above must still be
  # refused, and this must run. (A2)
  qv_case 'Command: bash -c true < /dev/null > /dev/null' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  a Command carrying a redirect pair was refused: [$(cat "$qv_tmp/err")]"
  fi

  # A redirecting command that genuinely fails must still fail, so the anchor
  # did not turn the arm into a pass-through.
  qv_case 'Command: bash -c "exit 3" < /dev/null' 'Oracle class: deterministic'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  if [ "$?" -ne 3 ]; then
    qv_bad=1; echo "  a failing redirecting command did not report its own exit status"
  fi

  qv_case 'Command: none' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err" ||
    ! grep -q 'not configured' "$qv_tmp/err"; then
    qv_bad=1; echo "  Command: none no longer fails open"
  fi

  rm -rf "$qv_tmp"
  if [ "$qv_bad" -eq 0 ]; then
    pass "quiet-verify is silent on green, bounded on red, honours its budget, surfaces the summary, and refuses an undeclared oracle"
  else
    fault "quiet-verify does not meet its contract (see the lines above)"
  fi

  # The wrapper runs the Command the converged stop runs. It ran the raw
  # payload while the hook trimmed it and stripped a wrapping backtick pair,
  # so a backticked gate was exit 127 on a healthy suite every iteration (ada,
  # classnames, dayjs) and a `none` behind a markdown hard break was executed
  # as a command named none. Both consumers now take the payload from one
  # reader, which also reads the section under a heading that goes on past
  # its name, and a Command line holding nothing is named rather than
  # reported as not configured - the hook refuses it at the declaration.
  qv_tmp="$(mktemp -d)"
  qv_plan="$qv_tmp/PLAN.md"
  qv_bad=0
  # shellcheck disable=SC2016  # literal backticks are the fixture
  qv_case 'Command: `echo 5 passed`  ' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  a backticked Command was not run as the hook runs it: [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command: none  ' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err" ||
    ! grep -q 'not configured' "$qv_tmp/err"; then
    qv_bad=1; echo "  a padded none was not read as none: [$(cat "$qv_tmp/err")]"
  fi
  printf '## Verify command (the gate) \nCommand: bash -c "exit 3"\nOracle class: deterministic\n' > "$qv_plan"
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  if [ "$?" -ne 3 ]; then
    qv_bad=1; echo "  the Command under a suffixed Verify command heading was not run: [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command:' 'Oracle class: deterministic'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  if [ "$?" -ne 2 ] || ! grep -q 'Command line is empty' "$qv_tmp/err"; then
    qv_bad=1; echo "  an empty Command line was not named: [$(cat "$qv_tmp/err")]"
  fi
  # The nearest legal lines: no space after the colon has always run here.
  qv_case 'Command:true' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  Command:true no longer runs: [$(cat "$qv_tmp/err")]"
  fi
  rm -rf "$qv_tmp"
  if [ "$qv_bad" -eq 0 ]; then
    pass "quiet-verify runs the Command payload the converged stop runs (trimmed, one backtick pair stripped, any spelling of the heading) and names an empty one"
  else
    fault "quiet-verify and the stop hook read different Commands from one PLAN.md (see the lines above)"
  fi

  # A pipeline's exit status is its last stage's, so a failing suite behind
  # `| tee verify.log` - the ordinary way to keep a gate's output - was green
  # here every iteration and green at the converged stop. The Command runs
  # under pipefail, so a failure of any stage is the run's.
  qv_tmp="$(mktemp -d)"
  qv_plan="$qv_tmp/PLAN.md"
  qv_bad=0
  for qv_stage in 'tee verify.log' 'cat' 'grep -v noise' 'sed s/a/b/' 'sort'; do
    qv_case "Command: bash -c \"echo 3 failed; exit 1\" | $qv_stage" 'Oracle class: deterministic'
    bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
    if [ "$?" -ne 1 ] || ! grep -q '^verify: FAILED (exit 1,' "$qv_tmp/err"; then
      qv_bad=1; echo "  a suite that exited 1 behind | $qv_stage was not red: [$(cat "$qv_tmp/err")]"
    fi
  done
  if [ "$qv_bad" -eq 0 ]; then
    pass "quiet-verify is red when any stage of a piped Command fails (tee, cat, grep -v, sed, sort)"
  else
    fault "quiet-verify reports a failing suite behind a pipe as green (see the lines above)"
  fi

  # The legal neighbours, and the pipelines pipefail must not touch. A stage
  # that closes its pipe early (grep -q, head, an awk that exits) kills the
  # stage feeding it with SIGPIPE, status 141: under pipefail a healthy
  # `suite | grep -q "0 failures"` is red, and a Command that reads a
  # pipeline as its failure test (`... | grep -q FAIL && rc=1`, smithy-go's
  # gate) goes green over a red suite. A Command holding such a stage runs
  # as written, without pipefail.
  qv_bad=0
  qv_case 'Command: echo 5 passed | tee verify.log' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  a green piped Command is no longer green: [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command: seq 1 200000 | grep -q 5' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  a green gate whose last stage closes the pipe early is red: [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command: seq 1 200000 | head -n 1 | grep 1' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  a green gate with head mid-pipeline is red: [$(cat "$qv_tmp/err")]"
  fi
  # shellcheck disable=SC2016  # the payload is the fixture, run by the wrapper
  qv_case 'Command: o=$(echo "FAIL pkg"; seq 1 200000); rc=0; printf "%s\n" "$o" | grep -qE "^(FAIL|MODFAIL)" && rc=1; exit $rc' 'Oracle class: deterministic'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  if [ "$?" -ne 1 ]; then
    qv_bad=1; echo "  a red suite read through | grep -q FAIL && rc=1 went green: [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command: bash -c "exit 3"' 'Oracle class: deterministic'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  if [ "$?" -ne 3 ]; then
    qv_bad=1; echo "  a Command with no pipe no longer reports its own status: [$(cat "$qv_tmp/err")]"
  fi
  # Exit 141 is what an early-closing stage the engine does not recognise
  # looks like under pipefail, and the wrapper says so; the way out it names,
  # set +o pipefail at the head of the Command, has to work.
  qv_case 'Command: bash -c "exit 141"' 'Oracle class: deterministic'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  if [ "$?" -ne 141 ] || ! grep -q '^verify: exit 141 is SIGPIPE' "$qv_tmp/err" || ! grep -qF 'set +o pipefail' "$qv_tmp/err"; then
    qv_bad=1; echo "  exit 141 was not diagnosed as SIGPIPE under pipefail: [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command: bash -c "exit 1"' 'Oracle class: deterministic'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  if [ "$?" -ne 1 ] || grep -q 'SIGPIPE' "$qv_tmp/err"; then
    qv_bad=1; echo "  an ordinary exit 1 was diagnosed as SIGPIPE: [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command: set +o pipefail; bash -c "exit 1" | cat' 'Oracle class: deterministic'
  if ! bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; then
    qv_bad=1; echo "  set +o pipefail at the head of the Command did not opt out: [$(cat "$qv_tmp/err")]"
  fi
  rm -rf "$qv_tmp"
  if [ "$qv_bad" -eq 0 ]; then
    pass "quiet-verify leaves a green piped Command green, runs a Command with an early-closing stage (grep -q, head) as written, names exit 141 as SIGPIPE and honours set +o pipefail"
  else
    fault "quiet-verify changed the result of a legal piped Command (see the lines above)"
  fi
  # LIBS-3 / HB-8 / LIBS-7: the bound is enforced against a suite that ignores
  # SIGTERM, an explicit 0 is unset rather than unbounded, and a leading zero
  # in Verify duration is decimal. exit 124 of the Command's own reads as a
  # timeout (a Declined quirk), which makes the resolved bound observable at once.
  qv_tmp="$(mktemp -d)"; qv_plan="$qv_tmp/PLAN.md"; qv_bad=0
  qv_case "Command: trap '' TERM; sleep 30" 'Oracle class: deterministic'
  qv_s="$(date +%s)"
  JEFFY_VERIFY_TIMEOUT_SECONDS=1 bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"; qv_rc=$?
  qv_e=$(( $(date +%s) - qv_s ))
  if [ "$qv_rc" -ne 124 ] || [ "$qv_e" -ge 15 ] || ! grep -q '^verify: TIMEOUT after' "$qv_tmp/err"; then
    qv_bad=1; echo "  a TERM-ignoring suite ran ${qv_e}s past a 1s bound (rc=$qv_rc): [$(cat "$qv_tmp/err")]"
  fi
  qv_case 'Command: kill -9 $$' 'Oracle class: deterministic'
  JEFFY_VERIFY_TIMEOUT_SECONDS=60 bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  grep -q 'TIMEOUT' "$qv_tmp/err" && { qv_bad=1; echo "  a suite that died of its own SIGKILL well inside the bound read as a timeout: [$(cat "$qv_tmp/err")]"; }
  qv_case 'Command: exit 124' 'Oracle class: deterministic'
  JEFFY_VERIFY_TIMEOUT_SECONDS=0 bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  grep -q '(bound 240s)' "$qv_tmp/err" || { qv_bad=1; echo "  an explicit 0 did not resolve to the 240s default: [$(cat "$qv_tmp/err")]"; }
  qv_case 'Command: exit 124' 'Oracle class: deterministic' 'Verify duration: 0100s'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err"
  grep -q '(bound 300s)' "$qv_tmp/err" || { qv_bad=1; echo "  Verify duration 0100s did not resolve to 300s: [$(cat "$qv_tmp/err")]"; }
  qv_case 'Command: true' 'Oracle class: deterministic' 'Verify duration: 08s'
  bash "$qv_sh" "$qv_plan" "$qv_tmp" >/dev/null 2>"$qv_tmp/err" || { qv_bad=1; echo "  Verify duration 08s turned a green true red: [$(cat "$qv_tmp/err")]"; }
  rm -rf "$qv_tmp"
  if [ "$qv_bad" -eq 0 ]; then
    pass "quiet-verify ends a TERM-ignoring suite at the bound plus grace as a TIMEOUT, reads an explicit 0 as unset and a leading-zero duration as decimal (LIBS-3, HB-8, LIBS-7)"
  else
    fault "quiet-verify's bound is not what the chain resolves, or is not enforced (see the lines above)"
  fi
fi

# One ladder, two callers. The hook must resolve its converged-stop bound
# through the lib rather than carrying a second copy: two bounds that can
# drift is the defect this extraction exists to prevent, and it is the same
# lesson P1-19 taught about two definitions of one signal.
if grep -q 'jeffy_verify_bound' skills/jeffy/hooks/stop-hook.sh &&
  grep -q 'jeffy_verify_run' skills/jeffy/hooks/stop-hook.sh &&
  grep -q 'jeffy_verify_bound()' skills/jeffy/hooks/lib/quiet-verify.sh &&
  grep -q 'jeffy_verify_run()' skills/jeffy/hooks/lib/quiet-verify.sh &&
  ! grep -q 'elif command -v gtimeout' skills/jeffy/hooks/stop-hook.sh; then
  pass "the verify bound and runner are defined once in the lib and called by the hook (no forked timeout ladder)"
else
  fault "stop-hook.sh does not share the verify bound with the wrapper; two timeout ladders will drift"
fi

# K3. Blast-radius honesty. The loop runs unattended with permissions
#     relaxed, so the sandbox is the only boundary left and the operator
#     deserves one sentence about it - stated, never enforced. The detector
#     must answer with exactly one of three words and must never error: a
#     probe that dies at launch would take the run with it. (P2-22)
k3_sh=skills/jeffy/hooks/lib/detect-sandbox.sh
if [ ! -f "$k3_sh" ]; then
  fault "the sandbox detector $k3_sh is missing; the launch banner cannot state the blast radius"
else
  k3_plain="$(bash "$k3_sh" 2>/dev/null)"
  k3_declared="$(JEFFY_SANDBOXED=1 bash "$k3_sh" 2>/dev/null)"
  k3_bad=""
  case "$k3_plain" in yes|no|unknown) ;; *) k3_bad="plain run answered [$k3_plain]" ;; esac
  [ "$k3_declared" = "yes" ] || k3_bad="$k3_bad; JEFFY_SANDBOXED=1 answered [$k3_declared]"
  grep -q "^## Blast radius" SECURITY.md || k3_bad="$k3_bad; SECURITY.md carries no blast-radius section"
  if [ -z "$k3_bad" ]; then
    pass "the sandbox detector answers one of three words, honours an explicit declaration, and SECURITY.md states the blast radius"
  else
    fault "blast-radius honesty is broken:$k3_bad"
  fi
fi

# K4. Surface ceiling. A budget approved for a tree nobody measured is approved
#     blind, so pre-flight check 11 measures the tree and refuses above the
#     ceiling before any state file exists. The library must count tracked
#     source only - a vendored file and a markdown file do not count, and a
#     shell file does, which W1 added after a 20,000-line shell tree measured
#     one line and passed a ten-line ceiling - print
#     the measurement first, exit 3 over the ceiling with the relaunch flag in
#     its refusal, exit 0 under it, and exit 2 outside a git work tree rather
#     than reporting zero; and the skill must name both the library and the
#     flag, or the check exists in the tree and not at launch. (P1-77)
k4_sh=skills/jeffy/hooks/lib/measure-surface.sh
if [ ! -f "$k4_sh" ]; then
  fault "the surface measurer $k4_sh is missing; pre-flight check 11 has nothing to run"
else
  k4_bad=""
  k4_tmp="$(mktemp -d)"; k4_dir="$k4_tmp/repo"; mkdir -p "$k4_dir"
  git -C "$k4_dir" init -q
  mkdir -p "$k4_dir/vendor/x" "$k4_dir/src dir"
  printf 'a\nb\nc\n' > "$k4_dir/src dir/m.py"
  printf '1\n2\n' > "$k4_dir/vendor/x/v.py"
  printf 'x\n' > "$k4_dir/main.rs"
  printf 'e\nf\n' > "$k4_dir/run.sh"
  printf 'doc\n' > "$k4_dir/README.md"
  git -C "$k4_dir" add -A
  git -C "$k4_dir" -c user.email=jeffy@test -c user.name=jeffy -c core.autocrlf=false commit -qm fixture
  k4_out="$(bash "$k4_sh" "$k4_dir" 2>&1)"; k4_rc=$?
  [ "$k4_rc" = 0 ] || k4_bad="$k4_bad; plain run exited $k4_rc"
  [ "$(printf '%s\n' "$k4_out" | head -n 1)" = "lines=6 files=3" ] || k4_bad="$k4_bad; measured [$(printf '%s\n' "$k4_out" | head -n 1)], expected lines=6 files=3 (python, rust and shell counted; vendored and markdown excluded)"
  k4_over="$(bash "$k4_sh" "$k4_dir" --ceiling 3 2>&1)"; k4_rc=$?
  [ "$k4_rc" = 3 ] || k4_bad="$k4_bad; over the ceiling exited $k4_rc, expected 3"
  printf '%s\n' "$k4_over" | grep -q 'SURFACE OVER CEILING: 6 tracked source lines' || k4_bad="$k4_bad; the refusal does not state the measurement"
  printf '%s\n' "$k4_over" | grep -q -- '--max-surface 10000 ' || k4_bad="$k4_bad; the refusal does not name the relaunch flag with headroom above the measurement"
  bash "$k4_sh" "$k4_dir" --ceiling 6 >/dev/null 2>&1 || k4_bad="$k4_bad; at the ceiling exited $?, expected 0"
  k4_nogit="$k4_tmp/nogit"; mkdir -p "$k4_nogit"
  bash "$k4_sh" "$k4_nogit" >/dev/null 2>&1; k4_rc=$?
  [ "$k4_rc" = 2 ] || k4_bad="$k4_bad; a non-git root exited $k4_rc, expected 2"
  bash "$k4_sh" "$k4_dir" --ceiling x >/dev/null 2>&1; k4_rc=$?
  [ "$k4_rc" = 64 ] || k4_bad="$k4_bad; a non-numeric ceiling exited $k4_rc, expected 64"
  grep -q '^11\. Surface ceiling' skills/jeffy/SKILL.md || k4_bad="$k4_bad; SKILL.md carries no pre-flight check 11"
  grep -q 'measure-surface\.sh' skills/jeffy/SKILL.md || k4_bad="$k4_bad; SKILL.md never names the measurer"
  [ "$(grep -c -- '--max-surface' skills/jeffy/SKILL.md)" -ge 2 ] || k4_bad="$k4_bad; SKILL.md does not parse and document --max-surface"
  grep -q -- '--max-surface' docs/usage.md || k4_bad="$k4_bad; docs/usage.md does not document --max-surface"
  if [ -z "$k4_bad" ]; then
    pass "the surface measurer counts tracked source only, refuses over the ceiling with the relaunch flag, and the skill runs it as pre-flight check 11"
  else
    fault "the surface ceiling is broken:$k4_bad"
  fi
fi

# I. The product states its version, and it cannot drift from the release
#    record: the hook's JEFFY_VERSION must equal the newest release heading
#    in CHANGELOG.md. Both are bumped in the same release commit.
#
#    CHANGELOG.md is a maintainer file and is not published (see .gitignore),
#    so a clone of this repository does not carry one. The pairing is enforced
#    where the release is actually cut - the maintainer's tree - and skipped
#    elsewhere; faulting on its absence would make every CI leg red on a file
#    the repository is designed never to ship.
#    Every JEFFY_VERSION line, not the first: a second one stating a different
#    version is the drift this pairing exists to catch, and reading one with
#    head -n 1 would compare the CHANGELOG against whichever came first. The
#    CHANGELOG read below is head -n 1 on purpose and stays that way - the
#    newest release is the topmost heading, so first is the claim. (M1)
hook_ver="$(sed -n 's/^JEFFY_VERSION="\([0-9][0-9.]*\)"$/\1/p' skills/jeffy/hooks/stop-hook.sh \
  | sort -u | tr '\n' ' ' | sed 's/ $//')"
if [ -z "$hook_ver" ]; then
  fault "stop-hook.sh carries no JEFFY_VERSION=\"x.y.z\" line"
elif [ "${hook_ver#* }" != "$hook_ver" ]; then
  fault "stop-hook.sh states more than one JEFFY_VERSION [$hook_ver]; no single version is shipped"
elif [ ! -f CHANGELOG.md ]; then
  skip "JEFFY_VERSION/CHANGELOG pairing (no CHANGELOG.md; maintainer-only file)"
else
  cl_ver="$(sed -n 's/^## \[\([0-9][0-9.]*\)\].*/\1/p' CHANGELOG.md | head -n 1)"
  # P1-34: 1.8.1 and 1.8.2 both shipped JEFFY_VERSION="1.8.0" because this
  # pairing could not see the tag. A v* tag on HEAD is the release claim,
  # and it has to name the version the hook announces at every launch.
  head_tag="$(git tag --points-at HEAD 2>/dev/null | grep -E '^v[0-9]' | head -n 1)"
  if [ "$hook_ver" != "$cl_ver" ]; then
    fault "JEFFY_VERSION $hook_ver does not match the newest CHANGELOG release [$cl_ver]; bump them together"
  elif [ -n "$head_tag" ] && [ "$head_tag" != "v$hook_ver" ]; then
    fault "HEAD is tagged $head_tag but the hook ships JEFFY_VERSION $hook_ver; the tag names a version the engine does not announce (P1-34)"
  else
    pass "JEFFY_VERSION $hook_ver matches the newest CHANGELOG release heading${head_tag:+ and the tag $head_tag on HEAD}"
  fi
fi

# I1. The public repository carries one branch. A merged pull request's head
#     and a release staging branch both outlived their work on origin for two
#     weeks (claude/206-207-y1zglc, release/v1.24.0), because fork-hygiene.sh
#     skips this repository by design and nothing else looked. origin is asked
#     directly: a remote-tracking ref only knows what the last fetch saw.
#     Maintainer tree only, like the CHANGELOG pairing: on CI the branch under
#     test is itself a branch other than main.
if [ ! -f CHANGELOG.md ]; then
  skip "origin carries only main (maintainer-only; runs where the release is cut)"
elif ! origin_heads="$(git ls-remote --heads origin 2>/dev/null)"; then
  skip "origin carries only main (origin unreachable)"
else
  stray_heads="$(printf '%s\n' "$origin_heads" | sed -n 's|^.*refs/heads/||p' | grep -vx 'main' | tr '\n' ' ' | sed 's/ $//')"
  if [ -n "$stray_heads" ]; then
    fault "origin carries branches other than main [$stray_heads]; delete each once its work is on main"
  else
    pass "origin carries only main"
  fi
fi

# I2. The uv package states the same version. pyproject.toml is the PyPI
#     release record (1.23.0, `uv tool install jeffy-loop`): its version must
#     equal JEFFY_VERSION, or PyPI lists one engine and the installed hook
#     announces another at every launch, the P1-34 drift in a new coat. It
#     ships in every clone, so the pairing runs everywhere, unlike CHANGELOG.
if [ -f pyproject.toml ]; then
  py_ver="$(sed -n 's/^version = "\([0-9][0-9.]*\)"$/\1/p' pyproject.toml | head -n 1)"
  if [ -z "$py_ver" ]; then
    fault "pyproject.toml carries no version = \"x.y.z\" line; the PyPI release has no version to pair"
  elif [ "$py_ver" != "$hook_ver" ]; then
    fault "pyproject.toml version [$py_ver] does not match JEFFY_VERSION $hook_ver; the PyPI release would announce a different engine than it installs"
  else
    pass "pyproject.toml version $py_ver matches JEFFY_VERSION (the PyPI release and the engine agree)"
  fi
else
  skip "pyproject.toml/JEFFY_VERSION pairing (no pyproject.toml in this tree)"
fi

# J. Counts the published pages state are derived, never transcribed - the
#    class that produced three drift incidents in one day across two codebases.
#    Source of truth is the scorecard table: one row per project,
#    `| Project | Language | [details](...) ... | Fixed/Failed |`. A Fixed row
#    whose details link an evals/*/REPORT.md is one receipt; a Fixed row whose
#    details open with an italic *audit* tag is counted as fixed but not as a
#    loop convergence. A row whose result cell is neither Fixed nor Failed is
#    unclassifiable and faults rather than being dropped from the tally in
#    silence - that silence is what the old **converged** grep allowed, where
#    a typo'd marker just stopped counting.
#    On failure, remember the surfaces grep cannot see: the GitHub About
#    text, release bodies, and any live article state the same numbers.
# The scorecard is read from one named file and the markers that restate its
# totals from every published page, so the front page and the pages it links
# can carry the same number and none of them can carry a different one. The
# pages list is also what checks K and N read; add a page here, never inline.
scorecard="evals/README.md"
pub_docs=(README.md docs/usage.md docs/headless.md docs/how-it-works.md evals/README.md)
receipts=0
for receipt in evals/*/REPORT.md; do
  # An unmatched glob arrives as the literal pattern, so the -f test is what
  # makes an empty evals/ count zero rather than one.
  if [ -f "$receipt" ]; then receipts=$((receipts + 1)); fi
done
tbl_rows="$(grep -cE '^\| [^|]+ \| [^|]+ \| \[details\]\(' "$scorecard")"
tbl_receipts="$(grep -E '^\| [^|]+ \| [^|]+ \| \[details\]\(' "$scorecard" | grep -c '\[details\]([^)]*/REPORT\.md)')"
tbl_fixed="$(awk -F'|' '/^\| [^|]+ \| [^|]+ \| \[details\]\(/ { r=$5; gsub(/[ \t]/, "", r); if (r == "Fixed") c++ } END { print c+0 }' "$scorecard")"
tbl_failed="$(awk -F'|' '/^\| [^|]+ \| [^|]+ \| \[details\]\(/ { r=$5; gsub(/[ \t]/, "", r); if (r == "Failed") c++ } END { print c+0 }' "$scorecard")"
tbl_conv="$(awk -F'|' '/^\| [^|]+ \| [^|]+ \| \[details\]\(/ { r=$5; gsub(/[ \t]/, "", r); if (r == "Fixed" && $4 !~ /\[details\]\([^)]*\) - \*audit/) c++ } END { print c+0 }' "$scorecard")"
tbl_langs="$(awk -F'|' '/^\| [^|]+ \| [^|]+ \| \[details\]\(/ { r=$5; gsub(/[ \t]/, "", r); if (r == "Fixed") { gsub(/^[ \t]+|[ \t]+$/, "", $3); print $3 } }' "$scorecard" | sort -u | wc -l | tr -d ' ')"
tbl_odd="$(awk -F'|' '/^\| [^|]+ \| [^|]+ \| \[details\]\(/ { r=$5; gsub(/[ \t]/, "", r); if (r != "Fixed" && r != "Failed") print $2 }' "$scorecard" | wc -l | tr -d ' ')"
tbl_merged="$(grep -E '^\| [^|]+ \| [^|]+ \| \[details\]\(' "$scorecard" | grep -o '\[PR merged\](' | wc -l | tr -d ' ')"
tbl_issues="$(grep -E '^\| [^|]+ \| [^|]+ \| \[details\]\(' "$scorecard" | grep -o '\[issue filed\](' | wc -l | tr -d ' ')"
tbl_prs_open="$(grep -E '^\| [^|]+ \| [^|]+ \| \[details\]\(' "$scorecard" | grep -o '\[PR open\](' | wc -l | tr -d ' ')"
# A High hunt is not a corpus entry and has no scorecard row, but its merge
# is a merged patch (Jeff, 2026-09-06: only a merge enters the merged list).
# Such a merge is a bullet in the Merged upstream list whose PR URL appears in
# no scorecard row; each adds one patch, and each distinct repository one project.
# The exclusion compares whole PR URLs, extracted from the rows with their
# full number: a substring match found .../pull/123 inside a row's
# .../pull/1234 and dropped that hunt merge from both counts.
hunt_urls_of() { # $1 scorecard file
  local hu_u
  awk '/^## Merged upstream/{p=1; next} /^## /{p=0} p' "$1" | grep -oE '^- \*\*[^]]*\[[^]]+\]\(https://github\.com/[^/)]+/[^/)]+/pull/[0-9]+\) - merged\.\*\*' | grep -oE 'https://github\.com/[^/)]+/[^/)]+/pull/[0-9]+' | while IFS= read -r hu_u; do
    grep -E '^\| [^|]+ \| [^|]+ \| \[details\]\(' "$1" | grep -oE 'https://github\.com/[^/)]+/[^/)]+/pull/[0-9]+' | grep -qxF "$hu_u" || printf '%s\n' "$hu_u"
  done
}
# VB-2 (1.25.0): projects are a set, not a sum. A row's merged repository and
# a hunt's merged repository can be the same project (a hunt on a corpus
# target), and adding the two counts would state one project twice; the
# union is what "merged across N projects" claims. One function derives it so
# the fixture below and the published count cannot drift apart.
merged_projects_of() { # $1 scorecard file: distinct github.com/owner/repo with a merged patch, rows and hunt bullets as one set
  {
    grep -E '^\| [^|]+ \| [^|]+ \| \[details\]\(' "$1" | grep -oE '\[PR merged\]\(https://github\.com/[^/)]+/[^/)]+/pull/[0-9]+\)' | grep -oE 'github\.com/[^/)]+/[^/)]+'
    hunt_urls_of "$1" | grep -oE 'github\.com/[^/]+/[^/]+'
  } | sort -u | grep -c .
}
hu_tmp="$(mktemp -d)" || hu_tmp=""
if [ -z "$hu_tmp" ]; then
  fault "the hunt-merge exclusion fixture could not create its sandbox (mktemp failed)"
else
  {
    printf '| acme-lib | Go | [details](acme-lib/REPORT.md) - [PR merged](https://github.com/acme/lib/pull/1234) | Fixed |\n'
    printf '| acme-row | Go | [details](acme-row/REPORT.md) - [PR merged](https://github.com/acme/row/pull/77) | Fixed |\n'
    printf '\n## Merged upstream\n\n'
    printf -- '- **acme/lib [#123](https://github.com/acme/lib/pull/123) - merged.** A hunt merge whose number is a prefix of a row'"'"'s.\n'
    printf -- '- **acme/row [#77](https://github.com/acme/row/pull/77) - merged.** The row'"'"'s own merge, listed again.\n'
  } > "$hu_tmp/scorecard.md"
  hu_got="$(hunt_urls_of "$hu_tmp/scorecard.md" | tr '\n' ' ')"
  if [ "$hu_got" = "https://github.com/acme/lib/pull/123 " ]; then
    pass "check J counts a hunt merge whose PR number is a prefix of a scorecard row's, and still excludes a row's own merge"
  else
    fault "check J's hunt-merge exclusion read [$hu_got]: a hunt PR URL matched as a substring of a row's longer PR number, or a row's own merge was counted twice"
  fi
  # VB-2: acme/lib has a row merge (#1234) and a hunt merge (#123); acme/row has a row merge.
  # Two projects. A sum of row count (2) and hunt-repo count (1) says three.
  hu_mp="$(merged_projects_of "$hu_tmp/scorecard.md")"
  if [ "$hu_mp" = "2" ]; then
    pass "check J derives merged-projects as the set union of row and hunt repositories (a hunt on a corpus target is one project, not two)"
  else
    fault "check J's merged-projects read [$hu_mp] for two repositories, one of them merged by a row and a hunt: the count is a sum, not a set"
  fi
  rm -rf "$hu_tmp"
fi
hunt_urls="$(hunt_urls_of "$scorecard")"
hunt_merged="$(printf '%s\n' "$hunt_urls" | grep -c '/pull/')"
tbl_merged=$((tbl_merged + hunt_merged))
tbl_merged_projects="$(merged_projects_of "$scorecard")"
# Attempts that did not converge, from the ledger of every attempt, so the
# front page's failed-project count and this figure are two derivations of
# two tables rather than one typed number and one bridge sentence.
tbl_failed_attempts="$(awk -F'|' '/^\| / { o = $5; gsub(/^[ \t]+|[ \t]+$/, "", o); if (o ~ /not converged/) c++ } END { print c + 0 }' evals/ATTEMPTS.md)"
# Every marker of each kind, not the first: a second one is free to state a
# different number. Reading them all means the message names the defect
# rather than blaming the table for a number the pages disagree among
# themselves about. (M1) Extracted with grep -o, never a sed with a leading
# greedy .*, because a page ships two markers of one kind on a single line. (G1)
marker() { grep -oh "<!-- count:$1 -->[0-9][0-9]*<!-- /count -->" "${pub_docs[@]}" | tr -dc '0-9
' | grep -v '^$' | sort -u | tr '
' ' ' | sed 's/ $//'; }
claim_conv="$(marker converged)"; claim_langs="$(marker languages)"
claim_tested="$(marker tested)"; claim_fixed="$(marker fixed)"; claim_failed="$(marker failed)"
claim_merged="$(marker merged)"; claim_issues="$(marker issues)"
claim_prs_open="$(marker prs-open)"; claim_mp="$(marker merged-projects)"; claim_fa="$(marker failed-attempts)"
count_bad=""
# 1.22.0 (P0-11): High hunts live in their own table, `## High hunts` in the
# scorecard file, one row per hunt `| target | language | Highs closed | run |
# upstream |`, because a hunt is not a convergence and never joins those
# counts. Its two markers are derived only while the table exists and must be
# absent while it does not, so no page states a hunt count before the first
# hunt lands; the pair rides the same loop as every other derived count.
hunt_pairs=""
claim_hunts="$(marker hunts)"; claim_hh="$(marker hunt-highs)"
if grep -q '^## High hunts$' "$scorecard"; then
  tbl_hunts="$(awk '/^## High hunts$/ { t = 1; next } /^## / { t = 0 } t && /^\| [^|]+ \| [^|]+ \| *[0-9]+ *\|/ { c++ } END { print c + 0 }' "$scorecard")"
  tbl_hunt_highs="$(awk -F'|' '/^## High hunts$/ { t = 1; next } /^## / { t = 0 } t && /^\| [^|]+ \| [^|]+ \| *[0-9]+ *\|/ { gsub(/[ 	]/, "", $4); s += $4 } END { print s + 0 }' "$scorecard")"
  hunt_pairs="hunts:$claim_hunts:$tbl_hunts hunt-highs:$claim_hh:$tbl_hunt_highs"
elif [ -n "$claim_hunts$claim_hh" ]; then
  count_bad="${count_bad}count:hunts or count:hunt-highs markers stated [$claim_hunts|$claim_hh] with no ## High hunts table to derive them from; "
fi
for pair in "converged:$claim_conv:$tbl_conv" "languages:$claim_langs:$tbl_langs"             "tested:$claim_tested:$tbl_rows" "fixed:$claim_fixed:$tbl_fixed"             "failed:$claim_failed:$tbl_failed" "merged:$claim_merged:$tbl_merged"             "issues:$claim_issues:$tbl_issues" "prs-open:$claim_prs_open:$tbl_prs_open" "merged-projects:$claim_mp:$tbl_merged_projects" "failed-attempts:$claim_fa:$tbl_failed_attempts" $hunt_pairs; do
  k="${pair%%:*}"; rest="${pair#*:}"; c="${rest%%:*}"; t="${rest#*:}"
  if [ -z "$c" ]; then count_bad="${count_bad}no <!-- count:$k --> marker; "
  elif [ "${c#* }" != "$c" ]; then count_bad="${count_bad}count:$k markers disagree [$c]; "
  elif [ "$c" != "$t" ]; then count_bad="${count_bad}count:$k claims $c but the scorecard derives $t; "
  fi
done
if [ "$tbl_receipts" != "$receipts" ]; then
  fault "the scorecard ($scorecard) links $tbl_receipts REPORT.md receipts but evals/ holds $receipts; a new eval landed without its row (and the About text and live articles need the same edit)"
elif [ "$tbl_odd" != "0" ]; then
  fault "the scorecard ($scorecard) has $tbl_odd row(s) whose result cell is neither Fixed nor Failed; such a row is silently absent from every derived count"
elif [ -n "$count_bad" ]; then
  fault "published counts are not derived from the scorecard: ${count_bad%; }"
else
  pass "published counts are derived from the scorecard ($tbl_rows tested, $tbl_fixed fixed, $tbl_conv converged, $tbl_failed failed, $tbl_langs languages, $tbl_merged merged in $tbl_merged_projects projects, $tbl_prs_open open, $tbl_failed_attempts non-converged attempts)"
fi

# Jc. Every page that carries the language pie states one alt text, and it
#     is the derivation render-language-pie.py performs: converged rows by
#     language, largest first, ties alphabetical, one decimal place. Two
#     pages, one derivation, or the front page and the receipts page tell
#     two stories about the same table. C locale, because the renderer
#     sorts ties by codepoint.
pie_total="$(awk -F'|' '/^\| [^|]+ \| [^|]+ \| \[details\]\(/ { r = $5; gsub(/[ \t]/, "", r); if (r == "Fixed" && $4 !~ /\[details\]\([^)]*\) - \*audit/) c++ } END { print c + 0 }' "$scorecard")"
pie_expect="$(awk -F'|' '
  /^\| [^|]+ \| [^|]+ \| \[details\]\(/ {
    r = $5; gsub(/[ \t]/, "", r)
    if (r == "Fixed" && $4 !~ /\[details\]\([^)]*\) - \*audit/) {
      l = $3; gsub(/^[ \t]+|[ \t]+$/, "", l); n[l]++
    }
  }
  END { for (l in n) printf "%d\t%s\n", n[l], l }' "$scorecard" \
  | LC_ALL=C sort -t "$(printf '\t')" -k1,1nr -k2,2 \
  | awk -F'\t' -v t="$pie_total" '
    { out = out (out == "" ? "" : ", ") $2 " " $1 " at " sprintf("%.1f", 100 * $1 / t) " percent" }
    END { printf "Pie chart of the %d converged public targets by language: %s.", t, out }')"
# Every alt on every page, never the first on each: head -n 1 here was a
# first-site read of exactly the kind the comparison-discipline rule names,
# and the day the chart ships as a light and dark pair - which is how every
# other themed asset in media/ is already published - the second alt would
# have gone uncompared while the first kept the check green. The site count
# is published beside the page count so a run that compared fewer alts than
# the tree holds says so in the line a reader is already looking at. (U3)
pie_pages=0; pie_sites=0; pie_bad=""
for pie_doc in "${pub_docs[@]}"; do
  pie_seen=0
  while IFS= read -r pie_alt; do
    [ -n "$pie_alt" ] || continue
    pie_seen=$((pie_seen + 1))
    pie_sites=$((pie_sites + 1))
    [ "$pie_alt" = "$pie_expect" ] || pie_bad="${pie_bad}${pie_doc}#${pie_seen}; "
  done < <(grep -o 'alt="Pie chart of the [^"]*"' "$pie_doc" 2>/dev/null | sed 's/^alt="//; s/"$//')
  [ "$pie_seen" -gt 0 ] && pie_pages=$((pie_pages + 1))
done
if [ "$pie_pages" -eq 0 ]; then
  fault "no published page carries the language pie; the chart is the derived surface the front page is built around"
elif [ -n "$pie_bad" ]; then
  echo "expected: $pie_expect"
  fault "the language pie alt text is not the scorecard's derivation on: ${pie_bad%; }"
else
  pass "the language pie alt text is the scorecard's derivation on every page carrying it ($pie_pages pages, $pie_sites alt texts)"
fi

# N. Corpus-position claims are queries over the receipts table (P2-39): a
#    pre-registration and two receipts once claimed the corpus's first PHP,
#    Java and Ruby targets from session belief while the table held all
#    three languages, caught only because the pie alt text is derived by
#    script and disagreed with the prose beside it. Checkable subset, and
#    deliberately strict: a per-language ordinal ("first <Language> target",
#    "second <Language> target") in a published page or any receipt must match the
#    converged rows' count for that language - "first" demands exactly one,
#    so the durable wording for a historical first is the dated or
#    "after <name>" form that stays true when the second lands. The "Nth
#    language" claims must be distinct and within the language count.
#    Free-prose superlatives stay with the process rule; this is the half a
#    grep can hold.
ord_bad=""
ord_declined=""
# The class rule this check is held to: an extractor accounts for every member
# of its source and faults on what it cannot classify, because a member it
# drops is a claim nobody compared. Three sites here used to drop silently and
# all three now report. First, the source: the per-language counts come from
# column 5 of the receipts table, so a table reshape that moves the Iters cell
# leaves this loop with nothing to iterate and the check published agreement
# it never tested - reproduced by inserting one column, which took the read
# from 50 rows to 0 while a false "first Rust target" claim in the tree still
# passed. Second and third, the two ordinal vocabularies: an ordinal outside
# the case arms matched the locator and then fell through, so "sixth Go
# target" was invisible to a check that had already found it.
ord_words='first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth'
ord_num() { # ordinal word (lowercased) -> number, 0 when unclassifiable
  case "$1" in
    first) echo 1 ;; second) echo 2 ;; third) echo 3 ;; fourth) echo 4 ;;
    fifth) echo 5 ;; sixth) echo 6 ;; seventh) echo 7 ;; eighth) echo 8 ;;
    ninth) echo 9 ;; tenth) echo 10 ;; eleventh) echo 11 ;; twelfth) echo 12 ;;
    thirteenth) echo 13 ;; fourteenth) echo 14 ;; fifteenth) echo 15 ;;
    sixteenth) echo 16 ;; seventeenth) echo 17 ;; eighteenth) echo 18 ;;
    nineteenth) echo 19 ;; twentieth) echo 20 ;; *) echo 0 ;;
  esac
}
ord_counts="$(awk -F'|' '/^\| [^|]+ \| [^|]+ \| \[details\]\(/ { r=$5; gsub(/[ \t]/, "", r); if (r == "Fixed" && $4 !~ /\[details\]\([^)]*\) - \*audit/) { gsub(/^[ \t]+|[ \t]+$/, "", $3); print $3 } }' "$scorecard" | sort | uniq -c | awk '{print $1, $2}')"
if [ -z "$ord_counts" ]; then
  ord_bad="the receipts table yielded no converged row this check could read, so no ordinal was compared against anything; the extractor takes the language from column 3 and the result from column 5, and a table reshape blinds it while this check goes on reporting agreement; "
fi
# U3's discriminator, derived rather than believed. The locator below matches
# `<ordinal> <word> target` by position, so an innocent sentence naming a
# category rather than a language - "its first greenfield target" - is located
# and then cannot be compared, and faulting there turns the check red on prose
# that claims nothing about the corpus. What separates the two is that every
# language this table names begins with an uppercase letter, which is checked
# here rather than assumed: if one ever does not, the separation is unsound and
# this says so instead of silently declining a real claim.
ord_lc="$(printf '%s\n' "$ord_counts" | awk '{print $2}' | grep -cE '^[a-z]' || true)"
if [ "${ord_lc:-0}" -ne 0 ]; then
  ord_bad="$ord_bad the receipts table names $ord_lc language(s) starting lowercase, so a lowercase token can no longer be told from a language and this check's decline arm is unsound; "
fi
# T1, the class boundary: a value read out of a document is never
# interpolated into a pattern. It was, here - the language name went straight
# into an ERE - and two of the corpus's thirteen languages carry a
# metacharacter, so `(first|second) C++ target` matched nothing while the
# fixed-string search returned the claim. The check then published agreement
# over a receipt that contradicted the table. The loop is inverted rather
# than the value escaped: one pass with a pattern this check authored
# captures every ordinal claim, and the language it captured is compared to
# the table's languages as a string. Nothing derived reaches a regex.
ord_claims="$(grep -rhoiE "($ord_words) [^[:space:]]+ target" "${pub_docs[@]}" evals/*/REPORT.md 2>/dev/null | sort -u)"
while IFS= read -r pl_h; do
  [ -n "$pl_h" ] || continue
  pl_w="$(printf '%s' "$pl_h" | awk '{print tolower($1)}')"
  pl_lang="$(printf '%s' "$pl_h" | awk '{print $2}')"
  pl_n="$(ord_num "$pl_w")"
  if [ "$pl_n" -eq 0 ]; then
    ord_bad="$ord_bad'$pl_h' carries an ordinal this check located but cannot classify; widen ord_num or narrow the locator, never leave the pair disagreeing; "
    continue
  fi
  # Fixed-string lookup, never a match: the table's language is compared to
  # the claim's as text, so C++ and C# are ordinary members here.
  pl_cnt=""
  while read -r oc_n oc_l; do
    [ -n "$oc_l" ] || continue
    [ "$(printf '%s' "$oc_l" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$pl_lang" | tr '[:upper:]' '[:lower:]')" ] && pl_cnt="$oc_n"
  done <<ORDCNT
$ord_counts
ORDCNT
  if [ -z "$pl_cnt" ]; then
    case "$pl_lang" in
      [A-Z]*)
        ord_bad="$ord_bad'$pl_h' names a language the receipts table has no converged row for, so the ordinal was located and never compared; " ;;
      *)
        # Declined, not dropped: no table language begins this way, asserted
        # just above, so this claims nothing about the corpus. It is counted
        # and published in the pass message, because a member removed from
        # comparison without a reader ever seeing it is the defect this check
        # was written against.
        ord_declined="$ord_declined'$pl_h' " ;;
    esac
  elif [ "$pl_n" -eq 1 ]; then
    [ "$pl_cnt" -ne 1 ] && ord_bad="$ord_bad'$pl_h' vs $pl_cnt $pl_lang row(s); "
  else
    [ "$pl_cnt" -lt "$pl_n" ] && ord_bad="$ord_bad'$pl_h' vs $pl_cnt $pl_lang row(s); "
  fi
done <<ORDHITS
$ord_claims
ORDHITS
nth_langs="$(grep -rhoiE "the ($ord_words) language" "${pub_docs[@]}" evals/*/REPORT.md 2>/dev/null | awk '{print tolower($2)}' | sort)"
if [ -n "$nth_langs" ]; then
  # No duplicate test: a receipt and its README row legitimately restate
  # the same ordinal, and the two are indistinguishable from a real
  # conflict without per-language attribution the phrase does not carry.
  nth_max=0
  while IFS= read -r nw; do
    nn="$(ord_num "$nw")"
    if [ "$nn" -eq 0 ]; then
      ord_bad="${ord_bad}an Nth-language claim ('$nw') was located but cannot be classified; "
    fi
    [ "$nn" -gt "$nth_max" ] && nth_max=$nn
  done <<NTH
$(printf '%s\n' "$nth_langs" | sort -u)
NTH
  [ "$nth_max" -gt "$tbl_langs" ] && ord_bad="${ord_bad}an Nth-language claim ($nth_max) exceeds the derived language count ($tbl_langs); "
fi
if [ -n "$ord_bad" ]; then
  fault "corpus-position claim contradicts the receipts table: $ord_bad(P2-39: position claims are derived from the table at writing time, never recalled)"
else
  if [ -n "$ord_declined" ]; then
    pass "corpus-position ordinals agree with the receipts table; declined as naming no table language: $ord_declined(P2-39)"
  else
    pass "corpus-position ordinals agree with the receipts table (P2-39)"
  fi
fi

# J2. The scorecard says it is "ordered by upstream outcome", and nothing held
#     it to that: nine rows with a merged pull request sat below rows without
#     one until the page was resorted by hand. A Fixed row belongs to the first
#     group whose mark it carries - PR merged, fixed upstream, PR open, issue
#     filed - or to the rest, and a row of an earlier group below a row of a
#     later one is the fault, named with both rows.
so_order_fault() { # $1 the receipts page; prints the first Fixed row that sits below a row of a later group
  tr -d '\r' < "$1" | awk '
    function grp(row) {
      if (index(row, "PR merged")) return 0
      if (index(row, "fixed upstream")) return 1
      if (index(row, "PR open")) return 2
      if (index(row, "issue filed")) return 3
      return 4
    }
    function name(row,   c) { split(row, c, "|"); gsub(/^ +| +$/, "", c[2]); return c[2] }
    BEGIN { split("merged|fixed upstream|open|issue filed|rest", g, "|") }
    /^\| .* \| Fixed \|$/ {
      if (seen && grp($0) < grp(prev)) {
        printf "%s (%s) sits below %s (%s)\n", name($0), g[grp($0) + 1], name(prev), g[grp(prev) + 1]
        exit
      }
      prev = $0; seen = 1
    }'
}
so_tmp="$(mktemp -d)" || so_tmp=""
if [ -z "$so_tmp" ]; then
  fault "the scorecard order fixture could not create its sandbox (mktemp failed)"
else
  printf '| a | x [PR merged](u) | Fixed |\n| b | y [PR open](u) | Fixed |\n| c | z | Fixed |\n' > "$so_tmp/good.md"
  printf '| a | x [PR open](u) | Fixed |\n| b | y [PR merged](u) | Fixed |\n' > "$so_tmp/bad.md"
  if [ "$(so_order_fault "$so_tmp/bad.md")" = "b (merged) sits below a (open)" ] && [ -z "$(so_order_fault "$so_tmp/good.md")" ]; then
    pass "the scorecard order check names a merged row below an open one, and accepts an ordered page"
  else
    so_order_fault "$so_tmp/bad.md"; so_order_fault "$so_tmp/good.md"
    fault "the scorecard order check missed a merged row below an open one, or refused an ordered page"
  fi
  rm -rf "$so_tmp"
fi
so_fault="$(so_order_fault "$scorecard")"
so_rows="$(tr -d '\r' < "$scorecard" | grep -c '^| .* | Fixed |$')"
if [ -z "$so_fault" ] && [ "$so_rows" -gt 0 ]; then
  pass "the scorecard's Fixed rows are in outcome order"
else
  fault "the scorecard is out of its published order ($so_rows Fixed rows read): ${so_fault:-no Fixed row was read}"
fi

# L/M. Enumerations the product text asserts about the engine's own behaviour,
#      derived from the engine rather than transcribed beside it. Check J
#      covers the totals the published pages carry; these two cover the other
#      half of that class - a sentence that lists what the hook does,
#      which drifts the moment the hook grows a case and the prose does not.
#      Both are stated in more than one document, so both compare every
#      document that states them: SECURITY.md understated the truncator set
#      for a release while skills/jeffy/SKILL.md had it right, and a check
#      reading one file would have called that green.
#      PLAN.md's "Derived and settled claims" section carries the enumeration
#      of every such site and says of each one which check derives it or why
#      none does; add to that list rather than assuming this pair is all of
#      them.
# The timeout ladder moved into the shared lib in 1.13.0 (P1-50) so the
# hook and the loop-facing wrapper cannot drift. This check follows it:
# it derives the chain from wherever the assignments really are.
lm_hook="skills/jeffy/hooks/stop-hook.sh"
# The timeout ladder moved into the shared lib in 1.13.0 (P1-50) so the hook
# and the loop-facing wrapper cannot drift apart, while the truncator arm
# above still lives in the hook. Two derivations, two sources: pointing one
# variable at both is what blinded this pair during that extraction.
lm_to_src="skills/jeffy/hooks/lib/quiet-verify.sh"
# The published page that states the timeout chain and the verify bound
# beside the rule they enforce; checks M and P both read it.
chain_doc="docs/how-it-works.md"

# L. The refused pager/truncator set, from the case arm that sets vc_lint.
#    The extractor accounts for every alternative in that arm rather than
#    keeping the ones it recognises. A whitelist that drops what it does not
#    match is silently agreed with by product text that also omits it: add a
#    sixth truncator in a shape this pattern misses and the derived set, the
#    documents and this check all stay consistent with each other while the
#    engine refuses something none of them mention. The arm legitimately
#    carries two shapes, a bare token and that token's argument form, so the
#    rule is a partition: every alternative is one or the other, every
#    argument form has its bare token beside it, and anything left over is
#    reported with a leading ! and faults. (L1)
lm_trunc_raw="$(awk '
  /^[ \t]*[a-z|\\ *]+\)$/ && !seen {
    line = $0
    if (line ~ /head/ && line ~ /tail/) {
      gsub(/[ \t]/, "", line); sub(/\)$/, "", line)
      n = split(line, a, "|")
      for (i = 1; i <= n; i++) {
        if (a[i] ~ /^[a-z]+$/) { print a[i]; tok[a[i]] = 1 }
        else if (a[i] ~ /^[a-z]+\\\*$/) { b = a[i]; sub(/\\\*$/, "", b); argf[b] = 1 }
        else print "!" a[i]
      }
      seen = 1
    }
  }
  END { for (b in argf) if (!(b in tok)) print "!" b " (argument form with no bare token)" }
' "$lm_hook")"
lm_trunc_left="$(printf '%s\n' "$lm_trunc_raw" | grep '^!' | sed 's/^!//' | tr '\n' ' ')"
lm_trunc="$(printf '%s\n' "$lm_trunc_raw" | grep -v '^!' | grep -v '^$' | sort -u | tr '\n' ' ')"
#    Every site in each document is compared, never the first. Reading one with
#    head -n 1 left a second and contradicting sentence in the same file
#    unexamined: appending "refuses a final pager or truncator stage - `head` or
#    `tail` - and nothing else" to SECURITY.md was reproduced passing this check
#    green. The comparison here is deliberately a set - the hook's case arm
#    lists alternatives, and no order among them is claimed - which is the one
#    difference from check M below, where the claim is a sequence. (M1)
lm_trunc_bad=""
for lm_f in SECURITY.md skills/jeffy/SKILL.md; do
  lm_seen=0
  lm_sites="$(grep -o 'pager or truncator[^.]*' "$lm_f")"
  while IFS= read -r lm_site; do
    [ -n "$lm_site" ] || continue
    lm_seen=$((lm_seen + 1))
    # shellcheck disable=SC2016
    lm_got="$(printf '%s\n' "$lm_site" | grep -o '`[a-z]*`' | tr -d '`' | sort -u | tr '\n' ' ')"
    [ "$lm_got" = "$lm_trunc" ] || lm_trunc_bad="$lm_trunc_bad ${lm_f}#${lm_seen}[${lm_got}]"
  done < <(printf '%s\n' "$lm_sites")
  if [ "$lm_seen" -eq 0 ]; then
    lm_trunc_bad="$lm_trunc_bad $lm_f(states no 'pager or truncator' enumeration)"
  fi
done
if [ -z "$lm_trunc" ]; then
  fault "the hook's refused-truncator case arm could not be enumerated; the arm moved and this check went blind"
elif [ -n "$lm_trunc_left" ]; then
  fault "the hook's refused-truncator case arm carries an alternative this check cannot classify [$lm_trunc_left]; it would be dropped from the derived set and no document would be asked to state it"
elif [ -n "$lm_trunc_bad" ]; then
  fault "the hook refuses [$lm_trunc] but the product text disagrees:$lm_trunc_bad"
else
  pass "the refused pager/truncator set is derived from the hook in every document that states it ($lm_trunc)"
fi

# M. The verify-timeout fallback chain, from the vto assignments the hook
#    tries before it falls back to its own shell watchdog. The watchdog is not
#    a binary and carries no backticks, so it is not part of the derived set;
#    the anchor "a shell watchdog" is what locates the sentence in each file.
#    Same account-for-everything rule as check L, for the same reason: a
#    fourth candidate written in a shape this sed misses - quoted, or carrying
#    an argument - would leave the derived set silently, and the documents
#    that omit it would go on agreeing with a check that never saw it. So the
#    assignments are counted as well as extracted. The empty initialiser is
#    not a candidate and is excluded by name, never by falling through the
#    pattern, because falling through is the defect. (L1)
#    Order is the claim here, so order is what is compared. Both sides were
#    sorted, which made the sequence unobservable: reversing the chain in
#    README.md and SECURITY.md, so each named gtimeout before timeout where the
#    hook resolves timeout first, was reproduced passing this check green while
#    its own pass message printed the set alphabetically and called it a chain.
#    The dedupe is order-preserving for that reason, and every site in each
#    document is compared rather than the first. (M1)
lm_to="$(sed -n 's/^[ \t]*vto=\([a-z][a-z]*\)$/\1/p' "$lm_to_src" | awk '!seen[$0]++' | tr '\n' ' ')"
lm_to_cand="$(grep -c '^[ \t]*vto=' "$lm_to_src")"
lm_to_init="$(grep -c '^[ \t]*vto=""$' "$lm_to_src")"
lm_to_kept="$(sed -n 's/^[ \t]*vto=\([a-z][a-z]*\)$/\1/p' "$lm_to_src" | wc -l | tr -d '[:space:]')"
lm_to_want=$((lm_to_cand - lm_to_init))
lm_to_bad=""
for lm_f in "$chain_doc" SECURITY.md; do
  lm_seen=0
  # The site list is hoisted so the SC2016 directive attaches to an assignment
  # rather than to a loop terminator, and it is replayed with printf rather
  # than a heredoc: these sites carry backticks, which an expanding heredoc
  # would run as command substitution. (M1)
  # shellcheck disable=SC2016
  lm_sites="$(grep -oE '(`[a-z]+`[,;]?( +[a-z]+)? +){1,4}a shell watchdog' "$lm_f")"
  while IFS= read -r lm_site; do
    [ -n "$lm_site" ] || continue
    lm_seen=$((lm_seen + 1))
    # shellcheck disable=SC2016
    lm_got="$(printf '%s\n' "$lm_site" | grep -o '`[a-z]*`' | tr -d '`' | awk '!seen[$0]++' | tr '\n' ' ')"
    [ "$lm_got" = "$lm_to" ] || lm_to_bad="$lm_to_bad ${lm_f}#${lm_seen}[${lm_got}]"
  done < <(printf '%s\n' "$lm_sites")
  if [ "$lm_seen" -eq 0 ]; then
    lm_to_bad="$lm_to_bad $lm_f(states no fallback chain before its shell watchdog)"
  fi
done
if [ -z "$lm_to" ]; then
  fault "the hook's timeout fallback chain could not be enumerated; the vto assignments moved and this check went blind"
elif [ "$lm_to_kept" -ne "$lm_to_want" ]; then
  fault "the hook carries $lm_to_want vto assignments beyond the empty initialiser but this check extracted $lm_to_kept; one is written in a shape the pattern misses and would leave the derived set unnoticed"
elif [ -n "$lm_to_bad" ]; then
  fault "the hook resolves [$lm_to] before its shell watchdog but the product text disagrees:$lm_to_bad"
else
  pass "the verify-timeout fallback chain is derived from the hook in every document that states it ($lm_to then a shell watchdog)"
fi

# U. The pipe early-closer set, from the predicate the verify wrapper decides
#    pipefail with. Third member of L and M's class and the one that was
#    unguarded: five shipped documents stated this set in three spellings,
#    and every one of them named the two short grep flags alone while the
#    predicate has recognised three long forms since it was written. Nothing
#    was red, because nothing compared them. (U1)
#    The derivation accounts for every alternative rather than keeping the
#    ones it recognises, the rule L1 left behind: each member is extracted by
#    its own shape, then every classified member and all regex structure is
#    consumed from the payload, and a word-shaped token surviving that is
#    reported and faults rather than dropping silently out of the set.
#    The extraction is confirmed against the predicate instead of trusted:
#    one probe per derived member must really flip the predicate to +o, and a
#    control stage must leave it at -o, so a derivation that read dead text
#    cannot pass. A derived member with no probe faults too, because an
#    extracted member nobody drove is an unverified claim.
#    Every site in every document is compared, never the first.
uec_src="$lm_to_src"
uec_payload="$(awk '/^jeffy_verify_pipefail\(\)/ { f = 1 } f && /grep -Eq/ { print; exit }' "$uec_src" \
  | sed "s/.*grep -Eq '//; s/'; then[[:space:]]*\$//")"
uec_greps=""
printf '%s\n' "$uec_payload" | grep -q '\[ef\]?grep' && uec_greps="$(printf 'grep\negrep\nfgrep\n')"
uec_short="$(printf '%s\n' "$uec_payload" | grep -oE '\-\[A-Za-z\]\*\[[a-z]+\]' \
  | sed 's/.*\[\([a-z]*\)\]$/\1/' \
  | awk '{ for (i = 1; i <= length($0); i++) print "-" substr($0, i, 1) }')"
uec_long="$(printf '%s\n' "$uec_payload" | grep -oE '\-\-[a-z-]+')"
uec_cmd="$(printf '%s\n' "$uec_payload" | grep -oE '[|(][a-z]+(\[\[:space:\]\]|\()' | sed 's/^[|(]//; s/\[\[:space:\]\]$//; s/($//')"
uec_exit="$(printf '%s\n' "$uec_payload" | grep -oE 'awk\[\[:space:\]\]\[\^\|\]\*exit' | sed 's/.*/exit/')"
uec_set="$(printf '%s\n%s\n%s\n%s\n%s\n' "$uec_greps" "$uec_short" "$uec_long" "$uec_cmd" "$uec_exit" \
  | grep -v '^$' | sort -u)"
uec_want="$(printf '%s\n' "$uec_set" | tr '\n' ' ')"
# What the classification did not consume. Bracket expressions and POSIX
# classes are structure and come out first; every classified member comes out
# next; a word-shaped token left after that is an alternative this check would
# have dropped, and the documents would have agreed with the gap.
uec_rest="$(printf '%s\n' "$uec_payload" | sed 's/\[\[:[a-z]*:\]\]//g; s/\[\^[^]]*\]//g; s/\[ef\]?grep//g; s/-\[A-Za-z\]\*\[[a-z]*\]//g')"
for uec_m in $(printf '%s\n%s\n%s\n' "$uec_long" "$uec_cmd" "$uec_exit" | grep -v '^$'); do
  uec_rest="$(printf '%s\n' "$uec_rest" | sed "s/$(printf '%s' "$uec_m" | sed 's/[^a-zA-Z0-9]/\\&/g')//g")"
done
uec_left="$(printf '%s\n' "$uec_rest" | grep -oE '[a-z]{2,}|--?[a-z]+' | sort -u | tr '\n' ' ')"
# The predicate itself, lifted out and driven. Running it is what separates a
# derivation of the live rule from a derivation of a comment beside it.
uec_fn="$(sed -n '/^jeffy_verify_pipefail()/,/^}/p' "$uec_src")"
uec_pf() { ( eval "$uec_fn"; jeffy_verify_pipefail "$1" ); }
uec_unprobed=""; uec_dead=""
for uec_m in $uec_set; do
  case "$uec_m" in
    grep|egrep|fgrep)   uec_probe="suite | $uec_m -q PASS" ;;
    -q|--quiet|--silent) uec_probe="suite | grep $uec_m PASS" ;;
    -m|--max-count)     uec_probe="suite | grep $uec_m 1 PASS" ;;
    head)               uec_probe="suite | head" ;;
    awk|exit)           uec_probe="suite | awk '{exit}'" ;;
    *) uec_unprobed="$uec_unprobed $uec_m"; continue ;;
  esac
  [ "$(uec_pf "$uec_probe")" = "+o" ] || uec_dead="$uec_dead ${uec_m}[$uec_probe]"
done
uec_control="$(uec_pf 'suite | tee verify.log')"
# Floor plus discovery, the shape Q and P use: the five known sites are held
# to the set even if one drops the sentence, and any other shipped file that
# grows the sentence is held to it too.
uec_floor="$(printf '%s\n' \
  skills/jeffy/SKILL.md \
  skills/jeffy/references/plan-default.md \
  skills/jeffy/references/plan-highs.md \
  skills/jeffy/references/iteration-prompt.txt \
  skills/jeffy/references/iteration-prompt-highs.txt)"
uec_found="$(find skills -type f \( -name '*.md' -o -name '*.txt' \) -exec grep -l 'closes the pipe early' {} + 2>/dev/null)"
uec_docs="$(printf '%s\n%s\n' "$uec_floor" "$uec_found" | grep -v '^$' | sort -u)"
uec_bad=""
# The document set is read a line at a time rather than split on whitespace:
# a tracked document whose path carries a space arrives as two fragments
# otherwise, both of which hit the (missing) arm below, so the fault names
# the fragments and the document itself is never compared - a red suite over
# a document that agrees with the engine. Same idiom check Q uses for its own
# file set, and the same class as check 5's NUL-delimited walk. (U4)
while IFS= read -r uec_f; do
  [ -n "$uec_f" ] || continue
  if [ ! -f "$uec_f" ]; then uec_bad="$uec_bad $uec_f(missing)"; continue; fi
  uec_seen=0
  while IFS= read -r uec_site; do
    [ -n "$uec_site" ] || continue
    uec_seen=$((uec_seen + 1))
    # shellcheck disable=SC2016
    uec_got="$(printf '%s\n' "$uec_site" | grep -o '`[a-z-][a-z-]*`' | tr -d '`' | sort -u | tr '\n' ' ')"
    [ "$uec_got" = "$uec_want" ] || uec_bad="$uec_bad ${uec_f}#${uec_seen}[${uec_got}]"
  done < <(grep -o 'closes the pipe early ([^)]*)' "$uec_f")
  [ "$uec_seen" -gt 0 ] || uec_bad="$uec_bad $uec_f(states no early-closer enumeration)"
done < <(printf '%s\n' "$uec_docs")
if [ -z "$uec_payload" ]; then
  fault "the wrapper's early-closer predicate could not be located; jeffy_verify_pipefail moved and this check went blind"
elif [ -n "$uec_left" ]; then
  fault "the early-closer predicate carries an alternative this check cannot classify [$uec_left]; it would be dropped from the derived set and no document would be asked to state it"
elif [ -n "$uec_unprobed" ]; then
  fault "the early-closer set derives members this check never drives [$uec_unprobed]; an extracted member with no probe is an unverified claim"
elif [ -n "$uec_dead" ]; then
  fault "a derived early-closer does not actually flip the predicate:$uec_dead; the derivation is reading text the wrapper no longer acts on"
elif [ "$uec_control" != "-o" ]; then
  fault "the control stage (suite | tee verify.log) reads as an early closer, so the predicate answers +o for everything and every probe above is vacuous"
elif [ -n "$uec_bad" ]; then
  fault "the wrapper recognises [$uec_want] as early closers but the product text disagrees:$uec_bad"
else
  pass "the pipe early-closer set is derived from the wrapper's predicate, driven against it, and stated in every document that carries it ($uec_want)"
fi

# O. The evaluator artifact is required committed and unmodified, so its
#    hygiene cannot be repaired after the fact - a redaction would break the
#    very property the Stop hook checks. The rule therefore lands at write
#    time, in plan-default.md, and this check enforces what actually ships.
#    The artifact's audience is a clone. A path only the authoring machine can
#    resolve - a drive letter, a home directory, a Windows profile directory -
#    is not evidence to anyone else, and it republishes the operator's local
#    layout into a public tree. The drive-letter arm is anchored on a
#    non-letter because an unanchored [A-Za-z]:[/\] matches every https://
#    URL, which is the first thing an artifact full of command output contains.
#    Only tracked artifacts are in scope: an untracked one has not been
#    published, and a project that has never converged has none to check.
o_files="$(git ls-files '.jeffy/evaluator/*.md' 2>/dev/null)"
if [ -z "$o_files" ]; then
  pass "no tracked evaluator artifact to check for machine-absolute paths"
else
  o_bad=""
  o_n=0
  # NUL-delimited, never a split of the space-separated list above: an artifact
  # whose filename carries whitespace split into fragments, grep read paths
  # that do not exist, the artifact escaped the hygiene check entirely, and the
  # pass message counted the fragments as artifacts. Same defect L1 closed in
  # check P; this site survived it because L1's enumeration matched `in $(` and
  # this one splits a variable. The enumeration that covers both is
  # `grep -nE 'for [A-Za-z_][A-Za-z0-9_]* in \$' scripts/validate.sh`, which
  # now returns nothing here, in the hook or in the installers. (G2)
  while IFS= read -r -d '' o_f; do
    o_n=$((o_n + 1))
    o_hit="$(grep -nE '(^|[^A-Za-z])[A-Za-z]:[/\]|/home/|/Users/|AppData' "$o_f" | head -n 3)"
    if [ -n "$o_hit" ]; then
      o_bad="$o_bad$o_f
$o_hit
"
    fi
  done < <(git ls-files -z '.jeffy/evaluator/*.md' 2>/dev/null)
  if [ -n "$o_bad" ]; then
    printf '%s' "$o_bad"
    fault "an evaluator artifact names a machine-absolute path; name locations outside the repository with a placeholder defined once (\$SCRATCH) so the record reads on any clone"
  else
    pass "no tracked evaluator artifact names a machine-absolute path ($o_n artifacts)"
  fi
fi

# P. The converged-stop verify bound's derivation chain, regenerated from the
#    hook and compared byte for byte in every document that states it.
#    Check M already derives the chain of timeout *binaries* the same sentence
#    in README.md names - timeout, gtimeout, a shell watchdog - and that
#    proximity is exactly why this one was needed: 1.8.2 gave the *bound* a
#    second source (P1-31) while README went on calling 240 the default and
#    verify_timeout_seconds the only override, and check M did not fault
#    because the mechanism it derives never moved. Two mechanisms sharing one
#    sentence need two checks.
#    Nothing here classifies prose. The five fields come out of the hook, the
#    clause is rebuilt from them, and each document must carry that exact
#    string, which is the reason the wording is fixed rather than idiomatic
#    per file.
#    Every field is asserted, never merely extracted: a field that goes empty
#    faults instead of silently shortening the clause, and the default and the
#    floor must agree, because if they ever diverge "else 240s" stops naming
#    one number and this check has gone blind.
#    Every field is asserted to have matched exactly once, not merely to be
#    non-empty. A second matching line concatenates into the field, the clause
#    rebuilt from it carries an embedded newline, and grep -F reads that as two
#    alternative patterns - the first of which still matches every document. A
#    hook given a second `*) vt=$((vd * 5)) ;;` arm was reproduced passing this
#    check green while its own message printed the clause broken across a
#    newline. (M1)
# The bound is derived across two files since 1.13.0: the hook reads the
# state key, the shared lib resolves the rest. Enumerating from one of
# them alone is how this check went blind during that extraction, so it
# reads the pair as one source.
p_hook="$(mktemp)"
cat skills/jeffy/hooks/stop-hook.sh skills/jeffy/hooks/lib/quiet-verify.sh > "$p_hook"
# Newline-delimited rather than space-delimited, and enumerated NUL-safe below,
# because a space-delimited list fails open on exactly the input this check
# exists to catch: a tracked path carrying whitespace split into fragments, the
# membership grep failed on names that do not exist, and that document escaped
# the comparison in silence while the check reported green. (L1)
p_files="$chain_doc
skills/jeffy/SKILL.md
skills/jeffy/references/plan-default.md
skills/jeffy/references/plan-highs.md"
if [ ! -f "$p_hook" ]; then
  skip "verify-bound derivation chain (no $p_hook)"
else
  # The single quotes are deliberate: these are sed scripts matching the
  # hook's literal $ characters, not shell expansions. Without the directives
  # below, SC2016 is reported at info level on each, and check 5 above lints
  # with no severity flag, so info alone is enough to take its fault branch
  # and turn the Linux CI leg red while this host - where the linter is
  # absent, the one exclusion the Environment fingerprint declares - stays
  # green. That is how it shipped and how the gate caught it. A comment line
  # here must never open with the linter's own name, or it is parsed as a
  # malformed directive; the first fix for this finding did exactly that. (G2)
  # shellcheck disable=SC2016
  p_key="$(sed -n 's/^[ \t]*vt="\$(fm \([a-z_][a-z_]*\))"$/\1/p' "$p_hook")"
  # The label is read off the lib's scoped jeffy_plan_line call (P1-59), the
  # one place the measured-duration line is named in code.
  p_lbl="$(grep -o "jeffy_plan_line \"\$1\" '[A-Za-z][A-Za-z ]*'" "$p_hook" | sed "s/.*'\(.*\)'/\1/")"
  # shellcheck disable=SC2016
  p_mul="$(sed -n 's/^[ \t]*\*) vt=\$((vd \* \([0-9][0-9]*\))).*/\1/p' "$p_hook")"
  p_dfl="$(sed -n "s/^[ \t]*'' | \*\[!0-9\]\*) vt=\([0-9][0-9]*\) ;;.*/\1/p" "$p_hook")"
  # shellcheck disable=SC2016
  p_flr="$(grep -o '\[ "\$vt" -lt [0-9][0-9]* \]' "$p_hook" | tr -dc '0-9\n' | grep -v '^$')"
  p_missing=""
  p_multi=""
  p_field() {
    if [ -z "$2" ]; then
      p_missing="$p_missing $1"
    else
      p_n="$(printf '%s\n' "$2" | wc -l | tr -d '[:space:]')"
      [ "$p_n" -gt 1 ] && p_multi="$p_multi $1(x$p_n)"
    fi
    return 0
  }
  p_field "state key" "$p_key"
  p_field "PLAN label" "$p_lbl"
  p_field "multiplier" "$p_mul"
  p_field "default" "$p_dfl"
  p_field "floor" "$p_flr"
  # The document set is the hook's own state key rather than a list typed here:
  # a fourth document that discusses the bound joins the comparison in the
  # commit that introduces it instead of drifting outside a hardcoded three.
  # The seed list stays as the floor, so a document that drops the key entirely
  # is still required to carry the clause, and nothing is skipped where git is
  # absent. (M1)
  if [ -n "$p_key" ] && command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
    while IFS= read -r -d '' p_extra; do
      case "$p_extra" in evals/* | .jeffy/*) continue ;; esac
      grep -q -- "$p_key" "$p_extra" || continue
      printf '%s\n' "$p_files" | grep -Fxq -- "$p_extra" || p_files="$p_files
$p_extra"
    done < <(git ls-files -z '*.md')
  fi
  if [ -n "$p_missing" ]; then
    fault "the hook's verify-bound derivation could not be enumerated (no$p_missing); the assignments moved and this check went blind"
  elif [ -n "$p_multi" ]; then
    fault "the hook's verify-bound derivation matched more than once ($p_multi); the rebuilt clause would carry an embedded newline, which grep -F reads as alternative patterns and this check would satisfy on the first line alone"
  elif [ "$p_dfl" != "$p_flr" ]; then
    fault "the hook's verify-bound default ($p_dfl) and floor ($p_flr) disagree, so no single number names the last link of the chain"
  else
    # shellcheck disable=SC2016
    p_want='`'"$p_key"'`, else `'"$p_lbl"'` x'"$p_mul"' floored at '"$p_flr"'s, else '"$p_dfl"'s'
    p_bad=""
    # Every statement of the chain in each document, not merely one. Requiring
    # the canonical string to be present is a presence read, and it left every
    # other statement of the same fact in that document unchecked: a second,
    # differing clause passed green beside the canonical one. The locator below
    # matches the clause by shape rather than by its values, so any restatement
    # carrying different numbers is found and compared. What it cannot see is a
    # restatement in free prose, and the answer to that is the one this project
    # already settled - documents state such a fact in one canonical form and it
    # is compared exactly, never classified from wording - which is why the
    # launcher skill's own paragraph was rewritten to state it once. (G3)
    # shellcheck disable=SC2016
    p_shape='`[a-z_][a-z_]*`, else `[A-Za-z][A-Za-z ]*` x[0-9][0-9]* floored at [0-9][0-9]*s, else [0-9][0-9]*s'
    while IFS= read -r p_f; do
      [ -n "$p_f" ] || continue
      if [ ! -f "$p_f" ]; then
        p_bad="$p_bad $p_f(absent)"
        continue
      fi
      p_sites="$(grep -o "$p_shape" "$p_f")"
      if [ -z "$p_sites" ]; then
        p_bad="$p_bad $p_f(states no bound-derivation chain)"
        continue
      fi
      p_i=0
      while IFS= read -r p_site; do
        [ -n "$p_site" ] || continue
        p_i=$((p_i + 1))
        [ "$p_site" = "$p_want" ] || p_bad="$p_bad ${p_f}#${p_i}[${p_site}]"
      done < <(printf '%s\n' "$p_sites")
    done < <(printf '%s\n' "$p_files")
    if [ -n "$p_bad" ]; then
      fault "the hook resolves the verify bound as [$p_want] but the product text disagrees:$p_bad"
    else
      pass "the verify-bound derivation chain is regenerated from the hook and stated identically in every document that carries it ($p_want)"
    fi
  fi
fi

# Q. The sandbox detector's answer set, derived from the echo statements in
#    detect-sandbox.sh and compared against every document that enumerates
#    it. The launcher acts on that set - it discloses the blast radius on one
#    answer and stays silent on the rest - so an answer the detector can give
#    that no document names is an answer the launcher has no instruction for,
#    and the disclosure is the one thing this engine says about what a run can
#    reach. (A4)
#    Nothing here classifies prose. Each document states the set in one
#    canonical form, the pipe-separated enumeration the loop state file's own
#    sandboxed line carries, and the locator matches that form by shape rather
#    than by its values, so a restatement naming a different set is found and
#    compared rather than passed over. The launcher skill's prose disposition
#    was narrowed to "any other answer" in the same commit for that reason: an
#    enumeration written twice in two grammars is exactly the drift this pair
#    of derivation checks exists to prevent.
#    The derivation accounts for every answer the detector prints rather than
#    the ones this pattern recognises: the echo statements are counted as well
#    as extracted, and any other output statement faults, because a detector
#    that answered through printf would leave the derived set silently and
#    every document omitting that answer would go on agreeing with a check
#    that never saw it. Same account-for-everything rule as checks L and M,
#    for the same reason. (L1)
#    The comparison is a set. These documents enumerate the values the answer
#    may take and claim no order among them, which is the difference from
#    check M, where the order of the chain is the claim itself. (M1)
#    What is derived here is the set each document publishes, and not which
#    member the banner keys on: that disposition is prose in the launcher's
#    own paragraph. It is the narrowing that makes the prose total - one
#    named answer discloses, any other stays silent - so an answer added to
#    the detector cannot leave the launcher with no instruction, and this
#    check is what tells a maintainer the new answer needs a decision.
#    The document set is the floor below widened from the tree: any tracked
#    markdown that names the detector and carries an enumeration joins the
#    comparison in the commit that introduces it. The floor pair must each
#    state the set, so rewriting one of them into a grammar this locator
#    cannot see faults rather than passing in silence; a widened document is
#    compared where it enumerates and is never required to.
q_src="skills/jeffy/hooks/lib/detect-sandbox.sh"
q_floor="SECURITY.md
skills/jeffy/SKILL.md"
if [ ! -f "$q_src" ]; then
  fault "$q_src is missing; the launcher's blast-radius disclosure has no detector to read"
else
  # Every echo wherever it sits on a line, never only a line-initial one, and
  # the comment lines removed first so a comment naming the word cannot
  # manufacture a disagreement. Anchoring at line start was the defect the
  # evaluator gate reproduced: an answer added as `if [ ... ]; then echo maybe;
  # exit 0; fi` on one line, or the same condensed with && and braces, was
  # missed by the extractor and by the counter at once, and the counts agreed
  # because both were blind the same way, so the derived set stayed three while
  # the detector really answered four. A guard that extracts and a guard that
  # counts must not share a blind spot. (E1)
  q_body="$(grep -v '^[[:space:]]*#' "$q_src")"
  # The whole argument, never its leading lowercase run and never its first
  # word: `echo no-signal` read as `no` and left the published set unchanged
  # on a branch no grading host executes, and after that class was narrowed to
  # one token `echo no reason-unknown` did the same thing for the same reason -
  # a truncated answer whose head is already published reads as agreement. The
  # argument is bounded by what ends a shell statement rather than by a class
  # that stops at the first space, with `#` among the terminators so a trailing
  # inline comment cannot be derived as part of an answer, and the trailing
  # whitespace that bound then admits is trimmed. An answer the documents
  # cannot spell in their pipe form faults on comparison, which is the right
  # direction. The strip is anchored rather than greedy because the argument
  # can now carry spaces and therefore the word `echo` itself, which a leading
  # `.*` would consume along with the real answer. (F1)
  q_hits="$(printf '%s\n' "$q_body" | grep -oE '(^|[^[:alnum:]_])echo +[^;&|)}#]+')"
  q_ans="$(printf '%s\n' "$q_hits" | sed -E 's/^[^[:alnum:]_]?echo[[:space:]]+//; s/[[:space:]]+$//' | grep -v '^$' | sort -u | tr '\n' ' ')"
  q_echo_all="$(printf '%s\n' "$q_body" | grep -oE '(^|[^[:alnum:]_])echo([^[:alnum:]_]|$)' | grep -c .)"
  q_echo_kept="$(printf '%s\n' "$q_hits" | grep -c .)"
  # The same widening on the other-output guard, for the same reason: a printf
  # answering mid-line is the shape this check would otherwise never see.
  q_other="$(printf '%s\n' "$q_body" | grep -nE '(^|[^[:alnum:]_])(printf|cat|tee)([^[:alnum:]_]|$)' | tr '\n' ' ')"
  q_files="$q_floor"
  if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
    while IFS= read -r -d '' q_extra; do
      case "$q_extra" in evals/* | .jeffy/*) continue ;; esac
      grep -q 'detect-sandbox\.sh' "$q_extra" || continue
      grep -qE '[a-z]+(\|[a-z]+)+' "$q_extra" || continue
      printf '%s\n' "$q_files" | grep -Fxq -- "$q_extra" || q_files="$q_files
$q_extra"
    done < <(git ls-files -z '*.md')
  fi
  q_bad=""
  while IFS= read -r q_f; do
    [ -n "$q_f" ] || continue
    if [ ! -f "$q_f" ]; then
      q_bad="$q_bad $q_f(absent)"
      continue
    fi
    q_sites="$(grep -oE '[a-z]+(\|[a-z]+)+' "$q_f")"
    if [ -z "$q_sites" ]; then
      q_bad="$q_bad $q_f(states no answer-set enumeration)"
      continue
    fi
    q_i=0
    while IFS= read -r q_site; do
      [ -n "$q_site" ] || continue
      q_i=$((q_i + 1))
      q_got="$(printf '%s\n' "$q_site" | tr '|' '\n' | sort -u | tr '\n' ' ')"
      [ "$q_got" = "$q_ans" ] || q_bad="$q_bad ${q_f}#${q_i}[${q_got}]"
    done < <(printf '%s\n' "$q_sites")
  done < <(printf '%s\n' "$q_files")
  if [ -z "$q_ans" ]; then
    fault "the sandbox detector's answers could not be enumerated; its echo statements moved and this check went blind"
  elif [ "$q_echo_kept" -ne "$q_echo_all" ]; then
    fault "$q_src carries $q_echo_all echo statements but this check extracted $q_echo_kept; one is written in a shape the pattern misses and would leave the derived answer set unnoticed"
  elif [ -n "$q_other" ]; then
    fault "$q_src answers through a statement other than echo ($q_other); the answer set is derived from its echo lines alone and would not see it"
  elif [ -n "$q_bad" ]; then
    fault "the sandbox detector answers [$q_ans] but the product text disagrees:$q_bad"
  else
    pass "the sandbox detector's answer set is derived from the detector in every document that enumerates it ($q_ans)"
  fi
fi

# R. The journal heading grammar's two enumerations - the ceremony keywords in
#    its fourth column and the status vocabulary in its fifth - derived from
#    the iteration prompt, which is the instruction the loop obeys, and
#    compared against every shipped document that restates the grammar. The
#    prompt is the authority here rather than one of two peers: the loop reads
#    it at every turn end and writes headings from it, while the journal
#    template documents the same grammar for a reader. Nothing derived one
#    from the other until now, so a release adding a status or a ceremony
#    keyword to the prompt left the template documenting a grammar the loop
#    no longer writes, and the drift shows up as product text disagreeing
#    with the product. (B1)
#    Both halves are compared because both are in the same line and only one
#    of them is inert: the Stop hook parses the fourth column - jeffy_iter_type
#    splits a heading on the pipe and reads f[4] against ROTATION and SALVAGE -
#    and never the fifth, so a ceremony-keyword drift can reach a mechanism
#    while a status drift misleads a reader. Fixing the half that was filed and
#    leaving its sibling in the same line unguarded is instance patching.
#    Each side is asserted to have matched exactly once, never merely to be
#    non-empty: a second match concatenates into the extracted value, and the
#    comparison then holds two enumerations against one, which is the defect
#    check P was repaired for. (M1)
#    The comparison is a set on both halves. The grammar lists alternatives for
#    one column and claims no order among them, which is check L's reason
#    rather than check M's. (M1)
r_prompt="skills/jeffy/references/iteration-prompt.txt"
r_prompt2="skills/jeffy/references/iteration-prompt-highs.txt"
r_floor="skills/jeffy/references/journal-default.md"
r_cer_pat='task-id or [A-Z][A-Za-z]*( or [A-Z][A-Za-z]*)*'
# Two tr calls rather than one carrying a duplicated replacement set: a set2
# shorter than set1 is padded by repeating its last character on GNU and is not
# something to rely on across the BSD userland the macOS leg runs, and the
# linter reports the duplicate at info level, which check 5 above takes its
# fault branch on. (B1)
r_set() { printf '%s\n' "$1" | tr '|' '\n' | tr ',' '\n' | sed 's/^ *//; s/ *$//' | sed '/^$/d' | sort -u | tr '\n' ' '; }
if [ ! -f "$r_prompt" ]; then
  fault "$r_prompt is missing; the journal heading grammar has no authority to derive from"
else
  r_st_raw="$(grep -oE 'status is one of [a-z, ]+' "$r_prompt" | sed 's/^status is one of //')"
  r_cer_raw="$(grep -oE "$r_cer_pat" "$r_prompt" | sed 's/^task-id or //')"
  r_st_n="$(printf '%s\n' "$r_st_raw" | grep -c .)"
  r_cer_n="$(printf '%s\n' "$r_cer_raw" | grep -c .)"
  r_st="$(r_set "$r_st_raw")"
  r_cer="$(r_set "$(printf '%s\n' "$r_cer_raw" | sed 's/ or /,/g')")"
  # 1.22.0 (P0-11): the High-hunt prompt writes the same headings from its own
  # single statement of the grammar, so the shipped vocabulary is the union of
  # the two prompts' status words, and the hunt's ceremony keywords are a
  # subset of the standard's - a hunt writes fewer ceremonies, never new ones.
  # Each prompt states its enumerations exactly once, for the reason above.
  r_st2_n=1; r_cer2_n=1; r_cer2_extra=""
  if [ -f "$r_prompt2" ]; then
    r_st2_raw="$(grep -oE 'status is one of [a-z, ]+' "$r_prompt2" | sed 's/^status is one of //')"
    r_cer2_raw="$(grep -oE "$r_cer_pat" "$r_prompt2" | sed 's/^task-id or //')"
    r_st2_n="$(printf '%s\n' "$r_st2_raw" | grep -c .)"
    r_cer2_n="$(printf '%s\n' "$r_cer2_raw" | grep -c .)"
    r_st="$(printf '%s %s' "$r_st" "$(r_set "$r_st2_raw")" | tr ' ' '\n' | sed '/^$/d' | sort -u | tr '\n' ' ')"
    for r_w in $(r_set "$(printf '%s\n' "$r_cer2_raw" | sed 's/ or /,/g')"); do
      printf '%s\n' "$r_cer" | tr ' ' '\n' | grep -qx -- "$r_w" || r_cer2_extra="$r_cer2_extra $r_w"
    done
  fi
  r_files="$r_floor"
  if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
    while IFS= read -r -d '' r_extra; do
      case "$r_extra" in evals/* | .jeffy/*) continue ;; esac
      grep -q '## iter <' "$r_extra" || continue
      printf '%s\n' "$r_files" | grep -Fxq -- "$r_extra" || r_files="$r_files
$r_extra"
    done < <(git ls-files -z '*.md')
  fi
  r_bad=""
  while IFS= read -r r_f; do
    [ -n "$r_f" ] || continue
    if [ ! -f "$r_f" ]; then
      r_bad="$r_bad $r_f(absent)"
      continue
    fi
    r_f_st_raw="$(grep -oE '[a-z]+(\|[a-z]+)+' "$r_f")"
    r_f_cer_raw="$(grep -oE "$r_cer_pat" "$r_f" | sed 's/^task-id or //')"
    r_f_st_n="$(printf '%s\n' "$r_f_st_raw" | grep -c .)"
    r_f_cer_n="$(printf '%s\n' "$r_f_cer_raw" | grep -c .)"
    if [ "$r_f_st_n" -ne 1 ] || [ "$r_f_cer_n" -ne 1 ]; then
      r_bad="$r_bad $r_f(states the grammar's enumerations $r_f_cer_n times and its status vocabulary $r_f_st_n times, not once each)"
      continue
    fi
    r_f_st="$(r_set "$r_f_st_raw")"
    r_f_cer="$(r_set "$(printf '%s\n' "$r_f_cer_raw" | sed 's/ or /,/g')")"
    [ "$r_f_st" = "$r_st" ] || r_bad="$r_bad ${r_f}(status[$r_f_st])"
    [ "$r_f_cer" = "$r_cer" ] || r_bad="$r_bad ${r_f}(ceremony[$r_f_cer])"
  done < <(printf '%s\n' "$r_files")
  if [ -z "$r_st" ] || [ -z "$r_cer" ]; then
    fault "the iteration prompt's journal heading grammar could not be enumerated (status [$r_st], ceremony [$r_cer]); the sentence moved and this check went blind"
  elif [ "$r_st_n" -ne 1 ] || [ "$r_cer_n" -ne 1 ]; then
    fault "the iteration prompt states its status vocabulary $r_st_n times and its ceremony keywords $r_cer_n times, not once each; a second statement concatenates into the derived set and this check would compare two enumerations against one"
  elif [ "$r_st2_n" -ne 1 ] || [ "$r_cer2_n" -ne 1 ]; then
    fault "the High-hunt prompt states its status vocabulary $r_st2_n times and its ceremony keywords $r_cer2_n times, not once each"
  elif [ -n "$r_cer2_extra" ]; then
    fault "the High-hunt prompt writes ceremony keywords the standard prompt does not [$r_cer2_extra]; a hunt writes fewer ceremonies, never new ones"
  elif [ -n "$r_bad" ]; then
    fault "the iteration prompt writes journal headings with ceremony keywords [$r_cer] and statuses [$r_st] but the shipped grammar disagrees:$r_bad"
  else
    pass "the journal heading grammar's ceremony keywords and status vocabulary are derived from both iteration prompts in every document that restates it ($r_cer/ $r_st)"
  fi
fi

# 6b. The iteration prompt's shape invariants: one single line, no double
#     quotes, no CR bytes. The Stop hook cats the file into its block reason
#     and jq handles the JSON encoding, so nothing breaks mechanically - these
#     invariants exist so the re-fed reason stays one homogeneous instruction
#     string (no stray line breaks splitting the discipline mid-sentence) and
#     so the file stays greppable as a single unit by the governance checks.
prompt_file=skills/jeffy/references/iteration-prompt.txt
# 1.22.0: the hunt prompt is re-fed by the same hook and holds the same shape.
for pf_file in "$prompt_file" skills/jeffy/references/iteration-prompt-highs.txt; do
  [ -f "$pf_file" ] || continue
  cr_count="$(tr -dc '\r' < "$pf_file" | wc -c)"
  nl_count="$(tr -dc '\n' < "$pf_file" | wc -c)"
  # One trailing LF is conventional and harmless; CR bytes and embedded
  # newlines are what the invariant forbids.
  ends_nl=0
  [ -s "$pf_file" ] && [ "$(tail -c 1 "$pf_file")" = "" ] && ends_nl=1
  if LC_ALL=C grep -q '"' "$pf_file"; then
    fault "$pf_file contains a double quote (breaks shell injection)"
  elif [ "$cr_count" -ne 0 ]; then
    fault "$pf_file contains a CR byte (breaks shell injection)"
  elif [ "$nl_count" -gt "$ends_nl" ]; then
    fault "$pf_file has an embedded newline: must be one line (a single trailing LF is fine)"
  else
    pass "$pf_file is a single line, no double quotes, no CR"
  fi
done

# 6b3. P1-73 (1.25.0): exploratory output is redirected, never printed whole.
#      Bash tool results were 21 to 32 percent of transcript bytes in three
#      measured runs (macaron x2, kotlinx-collections-immutable, 2026-10-11),
#      and the only output rule the prompt carried bounded the Verify command.
#      Both prompts state the redirect rule exactly once, and the edit-scope
#      sentence names .jeffy/scratch/ so the rule and the scope agree.
for ex_pf in "$prompt_file" skills/jeffy/references/iteration-prompt-highs.txt; do
  [ -f "$ex_pf" ] || continue
  ex_rule_n="$(grep -oF -- 'redirected to a file under .jeffy/scratch/' "$ex_pf" | wc -l | tr -d '[:space:]')"
  ex_scope="$(grep -o 'Edit only the files the task requires[^;]*' "$ex_pf" | head -n 1)"
  if [ "$ex_rule_n" -ne 1 ]; then
    fault "$ex_pf states the exploratory-output redirect rule $ex_rule_n times; it must appear exactly once"
  elif ! printf '%s' "$ex_scope" | grep -qF -- '.jeffy/scratch/'; then
    fault "$ex_pf redirects exploratory output under .jeffy/scratch/ but its edit-scope sentence does not name that path"
  elif ! grep -qF -- '.jeffy/scratch/ is ignored by git at bootstrap and never committed' "$ex_pf"; then
    fault "$ex_pf sends exploratory output to .jeffy/scratch/ without saying the path is ignored and never committed (a build log would enter every checkpoint)"
  else
    pass "$ex_pf redirects exploratory output to .jeffy/scratch/, lists it in the edit scope, and says it is never committed"
  fi
done
# The launcher ignores the three transient paths at every launch, and this repository, which
# runs the loop on itself, ignores the two that are new in 1.25.0 (review M1, M3).
ex_bad=""
for ex_path in '.claude/jeffy-loop.local.md' '.claude/jeffy-loop.local.md.refused' '.jeffy/scratch/'; do
  grep -qF -- "\`$ex_path\`" skills/jeffy/SKILL.md || ex_bad="$ex_bad $ex_path(SKILL.md)"
done
for ex_path in '.claude/jeffy-loop.local.md.refused' '.jeffy/scratch/'; do
  grep -qxF -- "$ex_path" .gitignore || ex_bad="$ex_bad $ex_path(.gitignore)"
done
if [ -z "$ex_bad" ]; then
  pass "the launcher gitignores the loop state, the refusal sidecar and .jeffy/scratch/ at bootstrap, and this repository ignores the two new paths"
else
  fault "transient paths not gitignored where the loop writes them:$ex_bad"
fi
# shellcheck disable=SC2016
if grep -qF -- 'a `--refeed` value other than `full` or `pointer`' skills/jeffy/SKILL.md; then
  pass "the launcher refuses an invalid --refeed value instead of running the full arm under a mislabelled flag (review M2)"
else
  fault "SKILL.md does not name an invalid --refeed value as a launch refusal"
fi
# shellcheck disable=SC2016
if grep -qF -- '--evaluator-probe' skills/jeffy/SKILL.md && grep -qF -- 'evaluator_probe:' skills/jeffy/SKILL.md \
  && grep -qF -- '--evaluator-probe' docs/usage.md; then
  pass "the launcher and the usage page name --evaluator-probe and the evaluator_probe state key"
else
  fault "SKILL.md or docs/usage.md does not name --evaluator-probe and its state key"
fi

# 6b2. P0-2 (1.9.0): the prompt's closing rule is the severity floor, and the
#      three clauses that make it safe each appear exactly once - the floor
#      itself, the carried-findings publication duty, and the evaluator
#      re-score. Exactly-once, not presence: a restatement is how the launcher
#      paragraph produced four consecutive gate findings, so the count is the
#      check. Each clause is one canonical substring; the documents state the
#      rule once and nothing else paraphrases it.
if [ -f "$prompt_file" ]; then
  p02_ok=1
  for p02_clause in 'zero open High and zero open Medium' 'lists each carried Low by ID' 're-score those closed tasks and every open or carried High or Medium'; do
    p02_n="$(grep -oF -- "$p02_clause" "$prompt_file" | wc -l | tr -d '[:space:]')"
    if [ "$p02_n" != "1" ]; then
      p02_ok=0
      fault "prompt clause '$p02_clause' appears $p02_n times, expected exactly 1 (the severity floor is stated once or it drifts)"
    fi
  done
  [ "$p02_ok" = "1" ] && pass "the severity-floor closing rule, carried-findings duty, and evaluator re-score each appear exactly once in the prompt"
fi

# 6c. The evaluator-gate marker is unique in the prompt. Check 6 only proves
#     presence, so a stray duplicate of the marker text elsewhere in the file
#     would keep check 6 green even with the gate section itself removed;
#     exactly one occurrence closes that hole. Dependency-free (grep, wc).
if [ -f "$prompt_file" ]; then
  ev_count="$(grep -oF -- "Evaluator gate:" "$prompt_file" | wc -l | tr -d '[:space:]')"
  if [ "$ev_count" = "1" ]; then
    pass "evaluator gate marker appears exactly once (removing the gate fails check 6)"
  else
    fault "evaluator gate marker count is $ev_count, expected exactly 1 (check 6 loses its teeth)"
  fi
fi

# 6d. The one-transaction exemption is the single crack in one task per
#     iteration and it exists on the convergence path alone. Check 6 proves the
#     clause is present; a second copy of it anywhere else in the prompt reads
#     as a general licence to batch, which is the discipline the exemption was
#     carved out of, and check 6 would stay green through it. Exactly one.
if [ -f "$prompt_file" ]; then
  ot_count="$(grep -oF -- "One transaction closes the run:" "$prompt_file" | wc -l | tr -d '[:space:]')"
  if [ "$ot_count" = "1" ]; then
    pass "one-transaction exemption appears exactly once (the convergence path is its only home)"
  else
    fault "one-transaction exemption count is $ot_count, expected exactly 1 (a second copy licenses batching)"
  fi
fi

# 6e. The evaluator bypass is gone from every reference file. Through 1.6.0 a
#     run that could not spawn the sub-agent recorded `Evaluator: unavailable`
#     and converged anyway - the graded party certifying its own gate away in
#     eleven characters, and ta used it in production. The rule lived in three
#     files and a copy left behind in any one of them teaches the bypass back
#     into existence, so the clause is asserted absent by name rather than
#     trusted to have been edited everywhere. Dependency-free (grep).
bypass_left=""
for ref_src in skills/jeffy/references/*.md skills/jeffy/references/*.txt skills/jeffy/SKILL.md; do
  [ -f "$ref_src" ] || continue
  if grep -qF -- "converge under the remaining conditions" "$ref_src"; then
    bypass_left="$bypass_left $ref_src"
  fi
done
if [ -z "$bypass_left" ]; then
  pass "no reference file still lets an unavailable evaluator converge the run"
else
  fault "the evaluator bypass clause survives in:$bypass_left (an unavailable gate must end the run blocked)"
fi

# 7. De-echo guard: the Stop hook pattern-matches promise tags in assistant
#    output, and a prompt that spells the tagged form gets echoed by the model
#    and ends runs early. The skill and the iteration prompt must describe the
#    promise without writing the tag, so the literal string must never appear.
for de_echo in skills/jeffy/SKILL.md skills/jeffy/references/iteration-prompt.txt skills/jeffy/references/iteration-prompt-highs.txt; do
  if grep -qF -- "<promise>" "$de_echo"; then
    fault "$de_echo contains a literal promise tag (de-echo guard)"
  else
    pass "$de_echo is free of literal promise tags"
  fi
done

# 8. install.sh runtime: run the real installer non-interactively against a
#    sandboxed HOME (stubbed claude on a narrowed PATH; the real jq linked in
#    when the host has one, a stub otherwise) and assert the skills and the
#    Stop hook actually land. With a real jq, also assert the hook got
#    registered in the sandbox settings.json and that a second run does not
#    duplicate the registration. Checks 1-5 are parse/lint-only; this is the
#    behavioral gate that catches a broken copy loop or path regression.
rt_tmp="$(mktemp -d)" || rt_tmp=""
if [ -z "$rt_tmp" ]; then
  fault "install.sh runtime check could not create its sandbox (mktemp failed)"
else
  rt_repo="$rt_tmp/repo"; rt_home="$rt_tmp/home"; rt_bin="$rt_tmp/bin"
  mkdir -p "$rt_repo" "$rt_home" "$rt_bin"
  cp install.sh "$rt_repo/" && cp -R skills "$rt_repo/skills"
  printf '#!/bin/sh\nexit 0\n' > "$rt_bin/claude"
  chmod +x "$rt_bin/claude"
  rt_real_jq=0
  if command -v jq >/dev/null 2>&1; then
    # Wrapper, not a symlink or copy: on the Windows runner jq is a Chocolatey
    # shim that resolves its target relative to its own location, so a copied
    # or MSYS-"symlinked" jq breaks. Exec-ing the original in place works
    # everywhere.
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v jq)" > "$rt_bin/jq"
    chmod +x "$rt_bin/jq"
    rt_real_jq=1
  else
    printf '#!/bin/sh\nexit 0\n' > "$rt_bin/jq"
    chmod +x "$rt_bin/jq"
  fi
  # P2-32: a file the shipped tree no longer carries is removed on install,
  # planted here so the first run has one to remove.
  mkdir -p "$rt_home/.claude/skills/jeffy/references"
  printf 'stale\n' > "$rt_home/.claude/skills/jeffy/references/enhance-plan-default.md"
  if HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/run.log" 2>&1 \
    && [ -f "$rt_home/.claude/skills/jeffy/SKILL.md" ] \
    && [ ! -f "$rt_home/.claude/skills/jeffy/references/enhance-plan-default.md" ] \
    && [ -f "$rt_home/.claude/skills/jeffy/references/iteration-prompt.txt" ] \
    && [ -f "$rt_home/.claude/skills/jeffy/hooks/stop-hook.sh" ] \
    && [ -f "$rt_home/.claude/skills/cancel-jeffy/SKILL.md" ]; then
    pass "install.sh runtime installs both skills and the Stop hook into a sandboxed HOME"
  else
    echo "---- install.sh sandbox run output ----"
    cat "$rt_tmp/run.log"
    echo "---------------------------------------"
    fault "install.sh runtime check failed (nonzero exit or missing installed files)"
  fi
  if [ "$rt_real_jq" -eq 1 ]; then
    rt_count() {
      jq '[.hooks.Stop[]?.hooks[]?.command // empty | select(contains("skills/jeffy/hooks/stop-hook.sh"))] | length' \
        "$rt_home/.claude/settings.json" 2>/dev/null || echo 0
    }
    if [ "$(rt_count)" = "1" ]; then
      pass "install.sh registers the Stop hook in the sandbox settings.json"
    else
      fault "install.sh did not register the Stop hook in the sandbox settings.json"
    fi
    HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/rerun.log" 2>&1 || true
    if [ "$(rt_count)" = "1" ]; then
      pass "install.sh hook registration is idempotent (second run adds nothing)"
    else
      echo "---- install.sh sandbox rerun output ----"
      cat "$rt_tmp/rerun.log"
      echo "-----------------------------------------"
      fault "install.sh duplicated or lost the hook registration on a second run"
    fi
    rt_timeouts() {
      jq -r '[.hooks.Stop[]?.hooks[]? | select((.command // "") | contains("skills/jeffy/hooks/stop-hook.sh")) | .timeout // "none" | tostring] | join(",")' \
        "$rt_home/.claude/settings.json" 2>/dev/null || echo ""
    }
    if [ "$(rt_timeouts)" = "1800" ]; then
      pass "install.sh registers the Stop hook with an 1800s timeout"
    else
      fault "install.sh fresh registration lacks the 1800s timeout (got: $(rt_timeouts))"
    fi
    # Legacy upgrade: a pre-1.2 registration without the timeout field gets
    # it added exactly once, and a further run leaves the file byte-identical.
    jq -n --arg cmd "bash \"$rt_home/.claude/skills/jeffy/hooks/stop-hook.sh\"" \
      '{hooks: {Stop: [{hooks: [{type: "command", command: $cmd}]}]}}' > "$rt_home/.claude/settings.json"
    HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/upgrade.log" 2>&1 || true
    if [ "$(rt_count)" = "1" ] && [ "$(rt_timeouts)" = "1800" ]; then
      cp "$rt_home/.claude/settings.json" "$rt_tmp/settings.after-upgrade"
      HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/upgrade2.log" 2>&1 || true
      if cmp -s "$rt_home/.claude/settings.json" "$rt_tmp/settings.after-upgrade"; then
        pass "install.sh upgrades a legacy registration to the 1800s timeout exactly once"
      else
        fault "install.sh kept rewriting the upgraded registration on later runs"
      fi
    else
      echo "---- install.sh upgrade run output ----"
      cat "$rt_tmp/upgrade.log"
      echo "---------------------------------------"
      fault "install.sh did not upgrade a legacy hook registration with the timeout"
    fi
    # P1-58: a 1.2-1.14 registration carries 600s, which the verify bound can
    # exceed; it moves to 1800s exactly once, and a later run leaves it alone.
    jq -n --arg cmd "bash \"$rt_home/.claude/skills/jeffy/hooks/stop-hook.sh\"" \
      '{hooks: {Stop: [{hooks: [{type: "command", command: $cmd, timeout: 600}]}]}}' > "$rt_home/.claude/settings.json"
    HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/upgrade600.log" 2>&1 || true
    if [ "$(rt_count)" = "1" ] && [ "$(rt_timeouts)" = "1800" ]; then
      cp "$rt_home/.claude/settings.json" "$rt_tmp/settings.after-600"
      HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/upgrade600b.log" 2>&1 || true
      if cmp -s "$rt_home/.claude/settings.json" "$rt_tmp/settings.after-600"; then
        pass "install.sh moves a 600s registration to 1800s exactly once (P1-58)"
      else
        fault "install.sh kept rewriting the 1800s registration on later runs"
      fi
    else
      cat "$rt_tmp/upgrade600.log"
      fault "install.sh left a 600s registration in place, below the bound the verify ladder can resolve (got: $(rt_timeouts))"
    fi
    # INSTALL-1: a registration carried in from another home names a hook that
    # does not exist; it is removed and this home's hook registered, never
    # reported as already registered.
    jq -n '{hooks: {Stop: [{hooks: [{type: "command", command: "bash \"/nonexistent-home/.claude/skills/jeffy/hooks/stop-hook.sh\"", timeout: 1800}]}]}}' > "$rt_home/.claude/settings.json"
    HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/dead.log" 2>&1 || true
    if [ "$(rt_count)" = "1" ] && grep -qF 'removed a Stop hook registration naming a hook that does not exist' "$rt_tmp/dead.log" \
      && jq -r '.hooks.Stop[].hooks[].command' "$rt_home/.claude/settings.json" | grep -qF "$rt_home/.claude/skills/jeffy/hooks/stop-hook.sh"; then
      pass "install.sh replaces a Stop registration whose hook path does not exist with this home's (INSTALL-1)"
    else
      cat "$rt_tmp/dead.log"
      fault "install.sh kept a Stop registration naming a hook that does not exist"
    fi
    # Control: a live registration spelled with ~ is kept verbatim, so the
    # prune never becomes a rewrite.
    jq -n '{hooks: {Stop: [{hooks: [{type: "command", command: "bash ~/.claude/skills/jeffy/hooks/stop-hook.sh", timeout: 1800}]}]}}' > "$rt_home/.claude/settings.json"
    cp "$rt_home/.claude/settings.json" "$rt_tmp/settings.tilde"
    HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/tilde.log" 2>&1 || true
    if cmp -s "$rt_home/.claude/settings.json" "$rt_tmp/settings.tilde" && grep -qF 'already registered' "$rt_tmp/tilde.log"; then
      pass "install.sh keeps a live registration spelled with ~ byte-identical (INSTALL-1 control)"
    else
      cat "$rt_tmp/tilde.log"
      fault "install.sh rewrote or removed a live registration spelled with ~"
    fi
    # Control: the installer writes the path quoted, so a home whose path holds
    # a space must still read as live, never as a dead registration.
    rt_sp_home="$rt_tmp/space home"; mkdir -p "$rt_sp_home"
    HOME="$rt_sp_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >/dev/null 2>&1 || true
    cp "$rt_sp_home/.claude/settings.json" "$rt_tmp/settings.space"
    HOME="$rt_sp_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/space.log" 2>&1 || true
    if cmp -s "$rt_sp_home/.claude/settings.json" "$rt_tmp/settings.space" && grep -qF 'already registered' "$rt_tmp/space.log" \
      && ! grep -qF 'does not exist' "$rt_tmp/space.log"; then
      pass "install.sh keeps a live registration whose quoted path holds a space (INSTALL-1 control)"
    else
      cat "$rt_tmp/space.log"
      fault "install.sh called a live registration whose path holds a space dead"
    fi
    # A file of only whitespace gets the hook, and a home holding an apostrophe
    # keeps its live registration rather than re-adding it.
    rt_bl_home="$rt_tmp/blank-home"; mkdir -p "$rt_bl_home/.claude"; printf '  \n' > "$rt_bl_home/.claude/settings.json"
    HOME="$rt_bl_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/blank.log" 2>&1 || true
    if grep -qF 'stop-hook.sh' "$rt_bl_home/.claude/settings.json"; then
      pass "install.sh registers the hook in a settings.json of only whitespace"
    else
      cat "$rt_tmp/blank.log"; fault "install.sh left a whitespace-only settings.json with no hook"
    fi
    rt_ap_home="$rt_tmp/o'neil home"; mkdir -p "$rt_ap_home"
    HOME="$rt_ap_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >/dev/null 2>&1 || true
    HOME="$rt_ap_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/apos.log" 2>&1 || true
    if grep -qF 'already registered' "$rt_tmp/apos.log" && ! grep -qF 'does not exist' "$rt_tmp/apos.log"; then
      pass "install.sh keeps a live registration under a home holding an apostrophe"
    else
      cat "$rt_tmp/apos.log"; fault "install.sh called a live registration dead under a home holding an apostrophe"
    fi
    rt_dl_home="$rt_tmp/d\$ollar"; mkdir -p "$rt_dl_home"
    HOME="$rt_dl_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >/dev/null 2>&1 || true
    HOME="$rt_dl_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/dollar.log" 2>&1 || true
    rt_dl_cmd="$(jq -r '.hooks.Stop[0].hooks[0].command' "$rt_dl_home/.claude/settings.json")"
    if grep -qF 'already registered' "$rt_tmp/dollar.log" && [ "$(bash -c "printf '%s' $(printf '%s' "${rt_dl_cmd#bash }")")" = "$rt_dl_home/.claude/skills/jeffy/hooks/stop-hook.sh" ]; then
      pass "install.sh escapes a dollar in the home path, so the shell reads the real path"
    else
      cat "$rt_tmp/dollar.log"; fault "install.sh registered a command the shell reads as another path: $rt_dl_cmd"
    fi
    # A settings.json that is a link stays one, and the mode it had stays.
    rt_ln_home="$rt_tmp/link-home"; mkdir -p "$rt_ln_home/.claude"
    rt_dot="$rt_tmp/dotfile.json"
    printf '{"model": "opus"}\n' > "$rt_dot"; chmod 640 "$rt_dot"
    ln -s "$rt_dot" "$rt_ln_home/.claude/settings.json" 2>/dev/null || true
    if [ ! -L "$rt_ln_home/.claude/settings.json" ]; then
      skip "install.sh keeps a linked settings.json (this filesystem made no symlink)"
    else
      HOME="$rt_ln_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/link.log" 2>&1 || true
      if [ -L "$rt_ln_home/.claude/settings.json" ] && grep -qF 'stop-hook.sh' "$rt_dot" && grep -qF 'opus' "$rt_dot" \
        && [ -n "$(find "$rt_dot" -perm 640)" ] && [ -z "$(find "$rt_tmp" -maxdepth 1 -name 'dotfile.json.*')" ]; then
        pass "install.sh writes through a linked settings.json, keeps its mode and leaves no temp file"
      else
        cat "$rt_tmp/link.log"; ls -la "$rt_ln_home/.claude" "$rt_tmp"
        fault "install.sh replaced a linked settings.json or changed its mode"
      fi
    fi
    # A link into a directory that cannot be written: no temp file can be made
    # beside the real file, so the installer says so and changes nothing.
    rt_ro_home="$rt_tmp/ro-home"; mkdir -p "$rt_ro_home/.claude" "$rt_tmp/ro-store"
    printf '{"model": "opus"}\n' > "$rt_tmp/ro-store/settings.json"
    ln -s "$rt_tmp/ro-store/settings.json" "$rt_ro_home/.claude/settings.json" 2>/dev/null || true
    chmod 555 "$rt_tmp/ro-store"
    if [ ! -L "$rt_ro_home/.claude/settings.json" ] || ( : > "$rt_tmp/ro-store/probe" ) 2>/dev/null; then
      chmod 755 "$rt_tmp/ro-store"; rm -f "$rt_tmp/ro-store/probe"
      skip "install.sh refuses a settings.json linked into a read-only directory (this filesystem made no symlink or ignores the mode)"
    else
      HOME="$rt_ro_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/ro.log" 2>&1; rt_ro_rc=$?
      if [ "$rt_ro_rc" -ne 0 ] && grep -qF '[FAILED]' "$rt_tmp/ro.log" && grep -qF 'not writable' "$rt_tmp/ro.log" \
        && ! grep -qi 'permission denied' "$rt_tmp/ro.log" && [ -L "$rt_ro_home/.claude/settings.json" ] \
        && [ "$(cat "$rt_tmp/ro-store/settings.json")" = '{"model": "opus"}' ]; then
        pass "install.sh refuses a settings.json linked into a read-only directory with a [FAILED] line and changes nothing"
      else
        cat "$rt_tmp/ro.log"; fault "install.sh did not refuse a settings.json linked into a read-only directory cleanly (rc $rt_ro_rc)"
      fi
      chmod 755 "$rt_tmp/ro-store"
    fi
  else
    skip "install.sh hook-registration assertions (jq not on PATH)"
  fi
  # The upgrade half of the exec bit, for the same reason check V records:
  # cp over an existing file keeps that file's mode.
  rt_hooks="$rt_home/.claude/skills/jeffy/hooks"
  if [ -f "$rt_hooks/lib/quiet-verify.sh" ]; then
    find "$rt_hooks" -type f -name '*.sh' -exec chmod 644 {} +
    if [ -x "$rt_hooks/lib/quiet-verify.sh" ]; then
      skip "install.sh upgrade restores the hook scripts' exec bit (this filesystem does not clear it)"
    else
      HOME="$rt_home" PATH="$rt_bin:/usr/bin:/bin" bash "$rt_repo/install.sh" </dev/null >"$rt_tmp/modes.log" 2>&1 || true
      rt_noexec="$(find "$rt_hooks" -type f -name '*.sh' ! -perm -u+x | sed "s|^$rt_hooks/||" | tr '
' ' ')"
      if [ -z "$rt_noexec" ]; then
        pass "install.sh over a 644 install leaves every hook script executable"
      else
        fault "install.sh over an existing install left hook scripts without the exec bit: $rt_noexec"
      fi
    fi
  else
    fault "install.sh runtime check found no installed hooks/lib/quiet-verify.sh to test the upgrade mode against"
  fi
  rm -rf "$rt_tmp"
fi

# 9. install.ps1 runtime, when a PowerShell interpreter is available (reuses
#     check 4's $ps). Mirror of check 8 for the Windows install path: stub
#     claude and jq first on PATH so no prompt fires, redirect the profile
#     (HOME for pwsh, USERPROFILE/HOMEDRIVE/HOMEPATH for Windows PowerShell),
#     and assert the skills and the Stop hook land, the hook gets registered
#     in the sandbox settings.json (PowerShell writes it natively, no jq
#     needed), and a second run does not duplicate the registration. Skips
#     cleanly without an interpreter.
if [ -n "$ps" ]; then
  pr_tmp="$(mktemp -d)" || pr_tmp=""
  if [ -z "$pr_tmp" ]; then
    fault "install.ps1 runtime check could not create its sandbox (mktemp failed)"
  else
    pr_repo="$pr_tmp/repo"; pr_home="$pr_tmp/home"; pr_bin="$pr_tmp/bin"
    mkdir -p "$pr_repo" "$pr_home" "$pr_bin"
    cp install.ps1 "$pr_repo/" && cp -R skills "$pr_repo/skills"
    printf '@echo off\r\nexit /b 0\r\n' > "$pr_bin/claude.bat"
    printf '@echo off\r\nexit /b 0\r\n' > "$pr_bin/jq.bat"
    printf '#!/bin/sh\nexit 0\n' > "$pr_bin/claude"
    printf '#!/bin/sh\nexit 0\n' > "$pr_bin/jq"
    chmod +x "$pr_bin/claude" "$pr_bin/jq"
    pr_home_n="$pr_home"; pr_file_n="$pr_repo/install.ps1"
    if command -v cygpath >/dev/null 2>&1; then
      pr_home_n="$(cygpath -w "$pr_home")"
      pr_file_n="$(cygpath -w "$pr_repo/install.ps1")"
    fi
    pr_drive="${pr_home_n%%\\*}"
    pr_rest="${pr_home_n#"$pr_drive"}"
    pr_run() {
      HOME="$pr_home" USERPROFILE="$pr_home_n" HOMEDRIVE="$pr_drive" HOMEPATH="$pr_rest" \
        PATH="$pr_bin:$PATH" "$ps" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$pr_file_n"
    }
    # -ExecutionPolicy Bypass: a stock Windows box defaults to Restricted, which
    # blocks -File and would spuriously fail the check; the flag scopes to this
    # process only.
    # P2-32: a file the shipped tree no longer carries is removed on install.
    mkdir -p "$pr_home/.claude/skills/jeffy/references"
    printf 'stale\n' > "$pr_home/.claude/skills/jeffy/references/enhance-plan-default.md"
    if pr_run >"$pr_tmp/run.log" 2>&1 \
      && [ -f "$pr_home/.claude/skills/jeffy/SKILL.md" ] \
      && [ ! -f "$pr_home/.claude/skills/jeffy/references/enhance-plan-default.md" ] \
      && [ -f "$pr_home/.claude/skills/jeffy/references/iteration-prompt.txt" ] \
      && [ -f "$pr_home/.claude/skills/jeffy/hooks/stop-hook.sh" ] \
      && [ -f "$pr_home/.claude/skills/cancel-jeffy/SKILL.md" ]; then
      pass "install.ps1 runtime installs both skills and the Stop hook into a sandboxed profile ($ps)"
    else
      echo "---- install.ps1 sandbox run output ----"
      cat "$pr_tmp/run.log"
      echo "----------------------------------------"
      fault "install.ps1 runtime check failed (nonzero exit or missing installed files)"
    fi
    pr_count() {
      grep -o 'skills/jeffy/hooks/stop-hook.sh' "$pr_home/.claude/settings.json" 2>/dev/null | wc -l | tr -d '[:space:]'
    }
    if [ "$(pr_count)" = "1" ]; then
      pass "install.ps1 registers the Stop hook in the sandbox settings.json ($ps)"
    else
      fault "install.ps1 did not register the Stop hook in the sandbox settings.json"
    fi
    pr_run >"$pr_tmp/rerun.log" 2>&1 || true
    if [ "$(pr_count)" = "1" ]; then
      pass "install.ps1 hook registration is idempotent (second run adds nothing) ($ps)"
    else
      echo "---- install.ps1 sandbox rerun output ----"
      cat "$pr_tmp/rerun.log"
      echo "------------------------------------------"
      fault "install.ps1 duplicated or lost the hook registration on a second run"
    fi
    # 1.15.0's stale-file sync computed each installed file's relative path by
    # string arithmetic against $HOME, and a $HOME spelled as an 8.3 short path
    # (RUNNER~1 on the CI runner) does not match the long path Get-ChildItem
    # reports: every installed file was removed as "not in this version". The
    # sync now lists relative names, and this runs the installer under the
    # short-path spelling to keep it that way.
    if command -v cygpath >/dev/null 2>&1 && pr_home_s="$(cygpath -d "$pr_home" 2>/dev/null)" && [ -n "$pr_home_s" ]; then
      pr_drive_s="${pr_home_s%%\\*}"; pr_rest_s="${pr_home_s#"$pr_drive_s"}"
      HOME="$pr_home" USERPROFILE="$pr_home_s" HOMEDRIVE="$pr_drive_s" HOMEPATH="$pr_rest_s" \
        PATH="$pr_bin:$PATH" "$ps" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$pr_file_n" >"$pr_tmp/short.log" 2>&1 || true
      if [ -f "$pr_home/.claude/skills/jeffy/SKILL.md" ] \
        && [ -f "$pr_home/.claude/skills/jeffy/hooks/stop-hook.sh" ] \
        && [ -f "$pr_home/.claude/skills/jeffy/hooks/lib/quiet-verify.sh" ] \
        && [ -f "$pr_home/.claude/skills/jeffy/references/iteration-prompt.txt" ] \
        && [ -f "$pr_home/.claude/skills/cancel-jeffy/SKILL.md" ] \
        && ! grep -q 'SKILL.md (not in this version)' "$pr_tmp/short.log"; then
        pass "install.ps1 keeps every installed file under an 8.3 short-path HOME ($ps)"
      else
        echo "---- install.ps1 short-path run output ----"
        cat "$pr_tmp/short.log"
        fault "install.ps1 removed installed files under an 8.3 short-path HOME (the 1.15.0 sync defect)"
      fi
    fi
    pr_timeout_count() {
      grep -c '"timeout": *1800' "$pr_home/.claude/settings.json" 2>/dev/null | tr -d '[:space:]'
    }
    if [ "$(pr_timeout_count)" = "1" ]; then
      pass "install.ps1 registers the Stop hook with an 1800s timeout ($ps)"
    else
      fault "install.ps1 fresh registration lacks the 1800s timeout"
    fi
    # Legacy upgrade: a pre-1.2 registration without the timeout field gets
    # it added exactly once, and a further run leaves the file byte-identical.
    printf '{\n  "hooks": {\n    "Stop": [\n      {\n        "hooks": [\n          { "type": "command", "command": "bash \\"%s\\"" }\n        ]\n      }\n    ]\n  }\n}\n' \
      "$pr_home/.claude/skills/jeffy/hooks/stop-hook.sh" > "$pr_home/.claude/settings.json"
    pr_run >"$pr_tmp/upgrade.log" 2>&1 || true
    if [ "$(pr_count)" = "1" ] && [ "$(pr_timeout_count)" = "1" ]; then
      cp "$pr_home/.claude/settings.json" "$pr_tmp/settings.after-upgrade"
      pr_run >"$pr_tmp/upgrade2.log" 2>&1 || true
      if cmp -s "$pr_home/.claude/settings.json" "$pr_tmp/settings.after-upgrade"; then
        pass "install.ps1 upgrades a legacy registration to the 1800s timeout exactly once ($ps)"
      else
        fault "install.ps1 kept rewriting the upgraded registration on later runs"
      fi
    else
      echo "---- install.ps1 upgrade run output ----"
      cat "$pr_tmp/upgrade.log"
      echo "----------------------------------------"
      fault "install.ps1 did not upgrade a legacy hook registration with the timeout"
    fi
    # INSTALL-1 mirror: a registration naming a hook that does not exist is
    # removed and this profile's hook registered.
    printf '{\n  "hooks": {\n    "Stop": [\n      {\n        "hooks": [\n          { "type": "command", "command": "bash \\"/nonexistent-home/.claude/skills/jeffy/hooks/stop-hook.sh\\"", "timeout": 1800 }\n        ]\n      }\n    ]\n  }\n}\n' \
      > "$pr_home/.claude/settings.json"
    pr_run >"$pr_tmp/dead.log" 2>&1 || true
    if [ "$(pr_count)" = "1" ] && grep -qF 'removed a Stop hook registration naming a hook that does not exist' "$pr_tmp/dead.log" \
      && ! grep -qF 'nonexistent-home' "$pr_home/.claude/settings.json"; then
      pass "install.ps1 replaces a Stop registration whose hook path does not exist with this profile's (INSTALL-1) ($ps)"
    else
      cat "$pr_tmp/dead.log"; cat "$pr_home/.claude/settings.json"
      fault "install.ps1 kept a Stop registration naming a hook that does not exist"
    fi
    # Control: a live hook whose quoted path holds a space is kept.
    pr_sp_hook="$pr_tmp/space home/.claude/skills/jeffy/hooks/stop-hook.sh"
    mkdir -p "${pr_sp_hook%/*}" && : > "$pr_sp_hook"
    pr_sp_n="$pr_sp_hook"
    command -v cygpath >/dev/null 2>&1 && pr_sp_n="$(cygpath -m "$pr_sp_hook")"
    printf '{\n  "hooks": {\n    "Stop": [\n      {\n        "hooks": [\n          { "type": "command", "command": "bash \\"%s\\"", "timeout": 1800 }\n        ]\n      }\n    ]\n  }\n}\n' \
      "$pr_sp_n" > "$pr_home/.claude/settings.json"
    pr_run >"$pr_tmp/space.log" 2>&1 || true
    if [ "$(pr_count)" = "1" ] && grep -qF 'space home' "$pr_home/.claude/settings.json" \
      && ! grep -qF 'does not exist' "$pr_tmp/space.log"; then
      pass "install.ps1 keeps a live registration whose quoted path holds a space (INSTALL-1 control) ($ps)"
    else
      cat "$pr_tmp/space.log"; cat "$pr_home/.claude/settings.json"
      fault "install.ps1 called a live registration whose path holds a space dead"
    fi
    # Control: install.sh run from Git Bash writes the hook as /c/...; the same
    # live hook read by install.ps1 is kept, never reported as missing.
    if command -v cygpath >/dev/null 2>&1; then
      pr_msys="$(cygpath -m "$pr_home/.claude/skills/jeffy/hooks/stop-hook.sh")"
      pr_msys="/$(printf '%s' "${pr_msys%%:*}" | tr '[:upper:]' '[:lower:]')${pr_msys#?:}"
      printf '{\n  "hooks": {\n    "Stop": [\n      {\n        "hooks": [\n          { "type": "command", "command": "bash \\"%s\\"", "timeout": 1800 }\n        ]\n      }\n    ]\n  }\n}\n' \
        "$pr_msys" > "$pr_home/.claude/settings.json"
      pr_run >"$pr_tmp/msys.log" 2>&1 || true
      if [ "$(pr_count)" = "1" ] && grep -qF "$pr_msys" "$pr_home/.claude/settings.json" \
        && ! grep -qF 'does not exist' "$pr_tmp/msys.log"; then
        pass "install.ps1 keeps a live registration written by Git Bash as /c/... (INSTALL-1 control) ($ps)"
      else
        cat "$pr_tmp/msys.log"; cat "$pr_home/.claude/settings.json"
        fault "install.ps1 called a live Git Bash /c/... registration dead"
      fi
    fi
    # settings.json is UTF-8 with no BOM. Windows PowerShell 5.1 reads that as
    # the ANSI page unless told, and the registration write then stores the damage.
    pr_e_acute="$(printf 'Jos\303\251')"; pr_check="$(printf '\342\234\223 done')"
    printf '{\n  "env": { "NAME": "%s", "TAG": "%s" }\n}\n' "$pr_e_acute" "$pr_check" > "$pr_home/.claude/settings.json"
    pr_run >"$pr_tmp/utf8.log" 2>&1 || true
    if [ "$(pr_count)" = "1" ] && LC_ALL=C grep -qF "$pr_e_acute" "$pr_home/.claude/settings.json" \
      && LC_ALL=C grep -qF "$pr_check" "$pr_home/.claude/settings.json"; then
      pass "install.ps1 keeps non-ASCII settings byte for byte when it registers the hook ($ps)"
    else
      cat "$pr_tmp/utf8.log"; cat "$pr_home/.claude/settings.json"
      fault "install.ps1 corrupted non-ASCII settings when it registered the hook"
    fi
    # A blank file or a JSON null is an empty object, and a null hooks key an empty one.
    pr_blank_bad=""
    for pr_blank in '  ' 'null' '{"hooks":null}'; do
      printf '%s\n' "$pr_blank" > "$pr_home/.claude/settings.json"
      pr_run >"$pr_tmp/blank.log" 2>&1 || true
      [ "$(pr_count)" = "1" ] || pr_blank_bad="$pr_blank_bad [$pr_blank]"
    done
    if [ -z "$pr_blank_bad" ]; then
      pass "install.ps1 registers the hook over a blank, null or hooks-null settings.json ($ps)"
    else
      cat "$pr_tmp/blank.log"; fault "install.ps1 registered nothing over:$pr_blank_bad"
    fi
    # A bracket in the home path is a wildcard to any cmdlet not given -LiteralPath.
    pr_br_home="$pr_tmp/h [w]"; mkdir -p "$pr_br_home/.claude"
    printf '{"model": "opus"}\n' > "$pr_br_home/.claude/settings.json"
    pr_br_n="$pr_br_home"
    command -v cygpath >/dev/null 2>&1 && pr_br_n="$(cygpath -w "$pr_br_home")"
    ( pr_home="$pr_br_home"; pr_home_n="$pr_br_n"; pr_drive="${pr_br_n%%\\*}"; pr_rest="${pr_br_n#"$pr_drive"}"; pr_run ) >"$pr_tmp/bracket.log" 2>&1 || true
    if grep -qF 'opus' "$pr_br_home/.claude/settings.json" && grep -qF 'stop-hook.sh' "$pr_br_home/.claude/settings.json"; then
      pass "install.ps1 keeps existing settings under a bracketed home path ($ps)"
    else
      cat "$pr_tmp/bracket.log"; cat "$pr_br_home/.claude/settings.json"
      fault "install.ps1 lost settings under a bracketed home path"
    fi
    rm -rf "$pr_tmp"
  fi
else
  skip "install.ps1 runtime check (no pwsh or powershell on PATH)"
fi

# 10. The fenced bash blocks in skills/jeffy/SKILL.md are executed verbatim at
#     launch (bootstrap, state-file write); parse each one so a syntax break
#     cannot ship. Placeholders like <PROJECT_ROOT> live inside quoted strings
#     or parse as redirections, so bash -n accepts them. Dependency-free
#     (awk, bash).
if [ -f skills/jeffy/SKILL.md ]; then
  fb_count="$(grep -c '^```bash$' skills/jeffy/SKILL.md)"
  fb_bad=0
  fb_i=1
  while [ "$fb_i" -le "$fb_count" ]; do
    fb_block="$(awk -v n="$fb_i" '/^```bash$/{c++; if(c==n){f=1; next}} /^```$/{if(f)exit} f' skills/jeffy/SKILL.md)"
    fb_err="$(printf '%s\n' "$fb_block" | bash -n 2>&1)"
    fb_rc=$?
    if [ "$fb_rc" -ne 0 ]; then
      [ -n "$fb_err" ] && echo "fenced block $fb_i: $fb_err"
      fault "a fenced bash block in skills/jeffy/SKILL.md has a syntax error (block $fb_i)"
      fb_bad=1
    elif printf '%s' "$fb_err" | grep -q 'here-document'; then
      # bash -n accepts an unterminated heredoc with only a warning; that is
      # exactly what a fence line inside a heredoc body produces after the awk
      # extraction truncates the block, so treat the warning as a failure.
      echo "fenced block $fb_i: $fb_err"
      fault "fenced block $fb_i has an unterminated here-document (a fence line inside a heredoc breaks extraction)"
      fb_bad=1
    fi
    fb_i=$((fb_i + 1))
  done
  if [ "$fb_bad" -eq 0 ] && [ "$fb_count" -gt 0 ]; then
    pass "all $fb_count fenced bash blocks in skills/jeffy/SKILL.md parse (bash -n)"
  elif [ "$fb_count" -eq 0 ]; then
    fault "expected fenced bash blocks in skills/jeffy/SKILL.md, found none (extraction broken?)"
  fi
fi

# 11. Stop hook behavior: run the real hook against a sandboxed project and
#     assert the loop-engine lifecycle end to end: a mid-budget stop is
#     blocked with the prompt and focus in the reason and the iteration
#     counter advanced; budget exhaustion deletes the state file and allows
#     the stop; the completion promise ends the run (via the stdin field and
#     via the transcript fallback) but only when its closing claims verify -
#     open tasks in Now, Next, or Later reject the promise with a corrective
#     re-feed, and a pending violation at budget exhaustion still ends the
#     run with a stderr note; the mid-budget re-feed carries iteration
#     hygiene notes when the finished iteration skipped its journal entry or
#     left tracked changes uncommitted (untracked files never fire it); the
#     stall gate stays silent on progress (a commit or a ledger change),
#     rides a STALL note on the first flat iteration, ends the run on the
#     second consecutive one, resets the strike on progress, degrades to
#     the ledger signal without git, and skips with a stderr note when no
#     signal exists, while budget exhaustion and the promise path stay
#     unaffected; a foreign session's state file is left untouched; and a
#     project with no state file is a silent no-op. Needs jq (the hook's own
#     runtime dependency); skips cleanly without it.
#     The fire log: a refusal or a run ending appends one line to
#     .jeffy/metrics/<run>.fires.tsv - epoch, iteration, path (lint,
#     declaration or end) and the rule's name. A fixture project holds more
#     than one run, so the two counters below read every log under it.
fl_n() { cat "$1"/.jeffy/metrics/*.fires.tsv 2>/dev/null | grep -c .; }
fl_has() { cat "$1"/.jeffy/metrics/*.fires.tsv 2>/dev/null | cut -f3,4 | grep -cxF -- "$2"; }
fl_tab="$(printf '\t')"
if command -v jq >/dev/null 2>&1; then
  hb_tmp="$(mktemp -d)" || hb_tmp=""
  if [ -z "$hb_tmp" ]; then
    fault "stop hook behavior check could not create its sandbox (mktemp failed)"
  else
    hb_hook="skills/jeffy/hooks/stop-hook.sh"
    hb_proj="$hb_tmp/proj"
    hb_state="$hb_proj/.claude/jeffy-loop.local.md"
    mkdir -p "$hb_proj/.claude"
    printf 'Do the jeffy iteration now.' > "$hb_tmp/prompt.txt"
    hb_write_state() { # $1 session_id, $2 iteration, $3 max_iterations, $4 optional verify_timeout_seconds
      {
        printf -- '---\n'
        printf 'session_id: %s\n' "$1"
        printf 'iteration: %s\n' "$2"
        printf 'max_iterations: %s\n' "$3"
        printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
        printf 'focus: speed\n'
        printf 'completion_promise: JEFFY CONVERGED\n'
        if [ -n "${4:-}" ]; then printf 'verify_timeout_seconds: %s\n' "$4"; fi
        printf 'started_at: 2026-01-01T00:00:00Z\n'
        printf -- '---\n'
        printf 'Jeffy loop state.\n'
      } > "$hb_state"
    }
    hb_state_addkey() { # $1 "key: value", inserted before the closing ---
      awk -v kv="$1" 'BEGIN { c = 0 } /^---$/ { c++; if (c == 2) print kv } { print }' "$hb_state" > "$hb_state.k" && mv "$hb_state.k" "$hb_state"
    }
    hb_write_plan() { # $1 command for PLAN.md's Command: line
      # The labeled line is the only shape the hook executes (the bare
      # first-line fallback was removed in 1.5.0), so every fixture that
      # wants its command run writes it here. The map holds one swept row,
      # because from 1.24.0 a declaration over a PLAN.md with no Surface
      # inventory section is refused.
      printf '# Plan\n\n## Verify command\nCommand: %s\n\n## Surface inventory\n- [x] core: swept at abc1234 - all entry points probed\n' "$1" > "$hb_proj/PLAN.md"
    }
    hb_write_plan_full() { # $1 Command: payload, $2... Surface inventory rows, one per line
      hb_cmd="$1"; shift
      {
        printf '# Plan\n\n## Verify command\nCommand: %s\n\n## Surface inventory\n' "$hb_cmd"
        for hb_row in "$@"; do printf '%s\n' "$hb_row"; done
      } > "$hb_proj/PLAN.md"
    }
    hb_write_plan_oracle() { # $1 Command payload, $2 Oracle class payload or ABSENT, $3 Environment fingerprint payload or ABSENT, $4... Surface inventory rows
      # ABSENT omits the line entirely, which is the pre-1.8.0 PLAN.md shape;
      # an empty payload writes the label with nothing after it, which is what
      # a template copied and never filled looks like once the placeholder is
      # deleted rather than answered.
      hb_cmd="$1"; hb_oc="$2"; hb_ef="$3"; shift 3
      {
        printf '# Plan\n\n## Verify command\nCommand: %s\n' "$hb_cmd"
        [ "$hb_oc" = ABSENT ] || printf 'Oracle class: %s\n' "$hb_oc"
        [ "$hb_ef" = ABSENT ] || printf 'Environment fingerprint: %s\n' "$hb_ef"
        printf '\n## Surface inventory\n'
        for hb_row in "$@"; do printf '%s\n' "$hb_row"; done
      } > "$hb_proj/PLAN.md"
    }
    hb_write_state_extra() { # $1 session_id, $2 iteration, $3 max_iterations, $4... raw frontmatter lines placed before started_at
      hb_sid="$1"; hb_it="$2"; hb_max="$3"; shift 3
      {
        printf -- '---\n'
        printf 'session_id: %s\n' "$hb_sid"
        printf 'iteration: %s\n' "$hb_it"
        printf 'max_iterations: %s\n' "$hb_max"
        printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
        printf 'focus: speed\n'
        printf 'completion_promise: JEFFY CONVERGED\n'
        for hb_extra in "$@"; do printf '%s\n' "$hb_extra"; done
        printf 'started_at: 2026-01-01T00:00:00Z\n'
        printf -- '---\n'
        printf 'Jeffy loop state.\n'
      } > "$hb_state"
    }
    hb_write_journal_entries() { # $1... full entry heading lines, each optionally <heading>:::<body line>
      # The preamble carries journal-default's unfenced grammar example so the
      # counting and rotation anchors are exercised against the same decoy the
      # real journals hold.
      {
        printf '# Journal\n\nAppend-only. Heading grammar, exactly:\n'
        printf '## iter <i>/<N> | <run-id> | <YYYY-MM-DD> | <task-id or AUDIT or RATCHET or WRAPUP or SALVAGE or ROTATION> | <done|blocked|audit|converged|salvage|rotation>\n'
        for hb_entry in "$@"; do
          hb_head="${hb_entry%%:::*}"
          hb_body='Task: t.'
          case "$hb_entry" in *:::*) hb_body="${hb_entry#*:::}" ;; esac
          printf '\n%s\n\n%s\n' "$hb_head" "$hb_body"
        done
      } > "$hb_proj/JOURNAL.md"
    }
    hb_write_state_stall() { # $1 session_id, $2 iteration, $3 max, $4 last_head, $5 last_backlog, $6 stall flag
      {
        printf -- '---\n'
        printf 'session_id: %s\n' "$1"
        printf 'iteration: %s\n' "$2"
        printf 'max_iterations: %s\n' "$3"
        printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
        printf 'focus: speed\n'
        printf 'completion_promise: JEFFY CONVERGED\n'
        printf 'last_head: %s\n' "$4"
        printf 'last_backlog: %s\n' "$5"
        printf 'stall: %s\n' "$6"
        printf 'started_at: 2026-01-01T00:00:00Z\n'
        printf -- '---\n'
        printf 'Jeffy loop state.\n'
      } > "$hb_state"
    }
    hb_write_journal() { # $1 iteration, $2 max - heading for harness session sess-1
      # Run token 000000 comes from the harness started_at of 2026-01-01T00:00:00Z.
      # The entry records a passing evaluator verdict because most fixtures
      # below declare convergence on it, and from 1.5.0 a closing entry that
      # states no verdict is itself the violation. The cases that exercise
      # that check write their own journals with hb_write_journal_entries.
      # From 1.24.0 a declaration also needs an AUDIT entry on the run's
      # record. It is written to the archive, the shape rotation leaves on a
      # long run, because JOURNAL.md here stays the single entry the hygiene
      # and index fixtures count.
      printf '# Journal\n\n## iter %s/%s | sess-1-000000 | 2026-01-01 | T1 | done\n\nTask: t.\nVerification: Evaluator: PASS - clean sweep.\n' "$1" "$2" > "$hb_proj/JOURNAL.md"
      hb_write_archive_audit
    }
    hb_write_archive_audit() { # the run's AUDIT entry, where rotation leaves it
      printf '# Journal archive\n\n## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit\n\nTask: t.\n' > "$hb_proj/JOURNAL-archive.md"
    }
    # Mirrors the hook's ledger signal exactly. From 1.8.0 that signal is a
    # digest of the task lines under Now, Next and Later rather than a cksum
    # of the whole file, so a fixture still checksumming the file would be
    # comparing a different quantity and every stall scenario turning on the
    # ledger would be testing nothing. Reads the current $hb_proj, so it is
    # correct in whichever sandbox the caller has switched to.
    hb_backlog_sig() {
      awk '
        { sub(/\r$/, "") }
        /^## Now$/ { sec = "Now"; next }
        /^## Next$/ { sec = "Next"; next }
        /^## Later$/ { sec = "Later"; next }
        /^## / { sec = "" }
        sec != "" && /^- \[[ b]\]/ { print sec "|" $0 }
      ' "$hb_proj/BACKLOG.md" | cksum | tr ' \t' '--'
    }
    hb_write_backlog() { # $1 optional open task line, $2 optional Converged line
      {
        printf '# Backlog\n\n## Now\n\n'
        if [ -n "${1:-}" ]; then printf '%s\n' "$1"; fi
        printf '\n## Next\n\n## Later\n\n## Converged\n\n'
        if [ -n "${2:-}" ]; then printf '%s\n' "$2"; fi
      } > "$hb_proj/BACKLOG.md"
    }
    # From 1.7.0 a declaration carrying Evaluator: PASS must point at the
    # artifact the gate wrote, so every sandbox that declares needs one, and
    # in a git sandbox it must be committed the way the checkpoint commits it.
    # Run token 000000 comes from the harness started_at, as everywhere else.
    hb_art_n=0
    hb_write_evaluator_artifact() { # $1 optional run id (default sess-1-000000), $2 optional invocation ordinal (default 1), $3 optional closing verdict text (default 'Verdict: PASS')
      # From 1.8.0 the path carries the invocation ordinal, so each verdict
      # is a distinct path no history operation can fold away. hb_art_n is
      # kept for content churn alone: a re-commit at the same ordinal has to
      # differ in bytes for the committed-and-unmodified test to mean
      # anything.
      hb_art_id="${1:-sess-1-000000}"
      hb_art_ord="${2:-1}"
      hb_art_n=$((hb_art_n + 1))
      mkdir -p "$hb_proj/.jeffy/evaluator"
      {
        printf '# Evaluator gate - run %s, invocation %s, iteration 2 of 3 (write %s)\n\n' "$hb_art_id" "$hb_art_ord" "$hb_art_n"
        printf 'Command: bash -c true\nExit: 0\n\n'
        printf '%s\n' "${3:-Verdict: PASS}"
      } > "$hb_proj/.jeffy/evaluator/$hb_art_id-$hb_art_ord.md"
    }
    # Takes the run id positionally like its sibling; shellcheck flags an
    # optional parameter no caller passes (SC2120), so the one caller passes
    # the default explicitly rather than the helper growing a second shape.
    hb_write_legacy_artifact() { # $1 run id - the pre-1.8.0 single path, for the fallback
      hb_art_id="$1"
      hb_art_n=$((hb_art_n + 1))
      mkdir -p "$hb_proj/.jeffy/evaluator"
      {
        printf '# Evaluator gate - run %s (pre-1.8.0 single-path artifact, write %s)\n\n' "$hb_art_id" "$hb_art_n"
        printf 'Command: bash -c true\nExit: 0\n\n'
        printf 'Verdict: PASS\n'
      } > "$hb_proj/.jeffy/evaluator/$hb_art_id.md"
    }
    # A PASS is dated against the Converged hash, because the contract
    # re-invokes the gate in the iteration that declares. A fixture whose
    # Converged line names a commit made after the sandbox was built has to
    # re-invoke too, and the nonce above is what makes each refresh a real
    # commit rather than a no-op.
    # shellcheck disable=SC2329
    hb_recommit_artifact() {
      hb_write_evaluator_artifact
      hb_git add -A -- .jeffy >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: evaluator artifact' >/dev/null 2>&1
    }
    hb_run() { # $1 session_id, $2 last_assistant_message, $3 transcript_path
      # Feed the hook from a file, not a pipe: the no-state fast path exits
      # before reading stdin, and a pipe writer would take a noisy EPIPE for
      # that (on Windows, "writing output failed: Invalid argument").
      jq -n --arg sid "$1" --arg lam "$2" --arg tr "$3" \
        '{session_id: $sid, last_assistant_message: $lam, transcript_path: $tr, hook_event_name: "Stop"}' \
        > "$hb_tmp/stdin.json"
      # Stderr is captured to its own file and then passed through, so a
      # caller's own 2> redirect still sees everything while every accept
      # assertion can also ask whether the hook ended the run by a ceiling -
      # an accept path that checks only empty stdout and a deleted state file
      # cannot tell "accepted" from "ended early", which is P2-34's defect.
      CLAUDE_PROJECT_DIR="$hb_proj" bash "$hb_hook" < "$hb_tmp/stdin.json" 2>"$hb_tmp/hb_err_cap.txt"
      hb_rc=$?
      cat "$hb_tmp/hb_err_cap.txt" >&2
      return "$hb_rc"
    }
    # True when the last hb_run did not end the run by a ceiling or guard:
    # the hook says "ending the run" on every such path, and an accept that
    # rode one of those is not the acceptance the fixture claims.
    hb_end_clean() { ! grep -q 'ending the run' "$hb_tmp/hb_err_cap.txt" 2>/dev/null; }

    hb_write_evaluator_artifact
    hb_write_state sess-1 1 3
    hb_write_journal 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Do the jeffy iteration now.' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Focus this run on: speed' \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook re-feeds mid-budget (block, iteration advanced, prompt and focus in reason)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mid-budget re-feed is broken"
    fi

    # Iteration hygiene: a journaled iteration re-feeds silently (asserted
    # above); a missing entry rides the re-feed as evidence with the counter
    # still advanced; a missing JOURNAL.md is infrastructure and fails open.
    hb_write_state sess-1 1 3
    hb_write_journal 2 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF '## iter 1/3 | sess-1' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook flags a missing journal entry on the re-feed (counter still advances)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let an unjournaled iteration re-feed silently"
    fi

    hb_write_state sess-1 1 3
    rm -f "$hb_proj/JOURNAL.md"
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
      && grep -q 'JOURNAL.md missing' "$hb_tmp/hb_err.txt"; then
      pass "stop hook fails open on a missing JOURNAL.md at the re-feed (stderr note)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled a missing JOURNAL.md at the re-feed"
    fi

    # Run identity: the heading's run-id must name the RUN, not the session.
    # Six /jeffy runs inside one Claude Code session all stamped the identical
    # eight characters on bukosabino/ta, so the journal could not say where one
    # run ended and the next began; reconstructing 64 iterations took the commit
    # timeline instead, and three attempts to count them from the journal were
    # wrong. The started_at time from the loop state disambiguates them.
    hb_write_state sess-1 1 3
    printf '# Journal\n\n## iter 1/3 | sess-1 | 2026-01-01 | T1 | done\n\nTask: t.\n' > "$hb_proj/JOURNAL.md"
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'sess-1-000000'; then
      pass "stop hook rejects a journal heading naming the session but not the run"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a session-only run-id (runs in one session are indistinguishable)"
    fi

    # A state file with no started_at (a run launched before the run token
    # shipped) falls back to the session prefix rather than trapping the run.
    hb_write_state sess-1 1 3
    grep -v '^started_at: ' "$hb_state" > "$hb_state.tmp" && mv "$hb_state.tmp" "$hb_state"
    printf '# Journal\n\n## iter 1/3 | sess-1 | 2026-01-01 | T1 | done\n\nTask: t.\n' > "$hb_proj/JOURNAL.md"
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE'; then
      pass "stop hook falls back to the session prefix when the state has no started_at"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook trapped a legacy state file that carries no started_at"
    fi

    # The re-feed carries the shipped iteration prompt, not the sandbox's one
    # sentence. At 33,731 bytes it is over the Windows command-line limit
    # (32,767), so a reason passed to jq as an argument fails there with
    # "Argument list too long", no block is printed, and a native-Windows run
    # ends after its first turn.
    cp "$hb_tmp/prompt.txt" "$hb_tmp/prompt.txt.sandbox"
    cp skills/jeffy/references/iteration-prompt.txt "$hb_tmp/prompt.txt"
    hb_write_state sess-1 1 3
    hb_write_journal 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ "$(printf '%s' "$hb_out" | jq -r '.reason | length')" -gt 30000 ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'This is jeffy iteration 2 of 3'; then
      pass "re-feed carries the full shipped prompt"
    else
      fault "re-feed with the shipped prompt did not block or truncated the reason"
    fi
    mv "$hb_tmp/prompt.txt.sandbox" "$hb_tmp/prompt.txt"

    hb_write_journal 1 3

    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook ends the run at budget exhaustion (state deleted, stop allowed)"
    else
      fault "stop hook did not end the run at budget exhaustion"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan none
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook honors the completion promise from last_assistant_message"
    else
      fault "stop hook missed the completion promise in last_assistant_message"
    fi

    hb_write_state sess-1 1 3
    hb_tr="$hb_tmp/transcript.jsonl"
    {
      jq -cn '{type: "user"}'
      jq -cn '{type: "assistant", message: {content: [{type: "text", text: "done <promise>JEFFY CONVERGED</promise>"}]}}'
    } > "$hb_tr"
    hb_out="$(hb_run sess-1 '' "$hb_tr")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook honors the completion promise via the transcript fallback"
    else
      fault "stop hook missed the completion promise in the transcript fallback"
    fi

    # Machine-checked converged stop: an open task in Now, Next, or Later
    # rejects the promise with a corrective re-feed (block, counter advanced,
    # evidence in the reason); an empty ledger accepts it; a pending
    # violation at budget exhaustion still ends the run, with a stderr note.
    hb_write_state sess-1 1 3
    hb_write_backlog '- [ ] T1: unfinished task'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'T1: unfinished task' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Do the jeffy iteration now.' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects the promise while open tasks remain (corrective re-feed)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a convergence promise with open backlog tasks"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts the promise once Now, Next, and Later are empty"
    else
      fault "stop hook rejected a legitimate convergence promise"
    fi

    # P0-2 (1.9.0): the closing test is a severity floor. An open Low is
    # carried, not blocking - the accept-path stderr note names it so the run
    # report cannot omit it. High, Medium, and any line whose severity the
    # parser cannot read still block, the last because a floor that guesses
    # is a floor gamed by omission.
    #
    # Five scenarios, and what each is alone in catching - established by
    # mutating the classifier five ways and reading which check fell, not by
    # inspection (E1). This paragraph used to say "one severity token mutated
    # between them, so each fails under exactly one mutation". That described
    # the four scenarios preceding R3 and was wrong about the set it named:
    # two of these differ by their class field rather than by a severity word,
    # and the fifth has no severity token to mutate at all.
    #   1. (Low) bare - the ) side of the classifier's [,)]. Narrow that class
    #      to , and this is the only check that falls, 259 of 260.
    #   2. (Low, docs, documentation) - the , side. Narrow the class to ) and
    #      only this one falls, 259 of 260.
    #   3. (Medium, ...) - Medium is outside the carried set. Widen the
    #      pattern to (Low|Medium) and only this one falls, 259 of 260.
    #   4. (High, ...) - the same for High, 259 of 260.
    #   5. no parenthetical at all - the fail-closed default, and the one with
    #      no isolating mutation. Saying so is the point rather than an
    #      omission: make the classifier fail open, carrying anything that is
    #      not High or Medium, and five checks fall together at 255 of 260.
    #      Its own is among them and names itself - "guessed a severity for an
    #      unparseable task line instead of failing closed" - and the other
    #      four fall because an unparseable line is then carried everywhere
    #      the converged stop reads a ledger. That blast radius is what
    #      failing open costs, not a weakness in this scenario.
    # The classifier's severity pattern ends [,)], so a Low is carried whether
    # its parenthetical names a class or not, and both alternatives are driven
    # here. R3: for one release only the comma side was, and a scenario set
    # that exercises one branch of the pattern it tests reads exactly like one
    # that exercises both. The bare form is not hypothetical: the template's
    # own Method says a legacy task line carrying no class is read as runtime,
    # so a ledger written before the class taxonomy existed reaches exactly
    # this branch at its declaration.
    hb_write_state sess-1 1 3
    hb_write_backlog '- [ ] X9 (Low): a bare severity, no class field. Acceptance: fixed.'
    hb_write_journal_entries '## iter 1/3 | sess-1-000000 | 2026-01-01 | T1 | done:::Verification: Evaluator: PASS - ok. Carried: X9.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
      && grep -q 'carried Low' "$hb_tmp/hb_err.txt" \
      && grep -qF 'X9 (Low)' "$hb_tmp/hb_err.txt"; then
      pass "stop hook carries a Low whose parenthetical names no class (the severity pattern's other branch)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook did not carry a bare (Low) task line; the severity floor reads only the comma form"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog '- [ ] X9 (Low, docs, documentation): imprecise sentence. Acceptance: rewritten.'
    hb_write_journal_entries '## iter 1/3 | sess-1-000000 | 2026-01-01 | T1 | done:::Verification: Evaluator: PASS - ok. Carried: X9.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
      && grep -q 'carried Low' "$hb_tmp/hb_err.txt" \
      && grep -qF 'X9 (Low' "$hb_tmp/hb_err.txt"; then
      pass "stop hook accepts a declaration whose only open task is a Low, naming it as carried (P0-2)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a declaration blocked only by a Low, or accepted it without naming the carried finding"
    fi
    hb_write_journal 1 3

    hb_write_state sess-1 1 3
    hb_write_backlog '- [ ] X9 (Medium, runtime, correctness): wrong value returned. Acceptance: fixed.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'still lists open High or Medium tasks' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'X9 (Medium'; then
      pass "stop hook still refuses a declaration with an open Medium under the severity floor"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let an open Medium through the severity floor"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog '- [ ] X9 (High, runtime, correctness): crash on empty input. Acceptance: fixed.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'still lists open High or Medium tasks'; then
      pass "stop hook still refuses a declaration with an open High under the severity floor"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let an open High through the severity floor"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog '- [ ] X9: a task line carrying no severity parenthetical at all'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no parseable severity'; then
      pass "stop hook fails closed on an open task with no parseable severity (P0-2 cannot be gamed by omission)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook guessed a severity for an unparseable task line instead of failing closed"
    fi
    # Restore the empty ledger the scenarios below assume; this block's
    # sandbox state is its own to clean up.
    hb_write_backlog ''

    # Surface-inventory check: a convergence claim covers the whole mapped
    # surface. Dimension scores claim only what an audit examined, so an
    # unswept row is unexamined code behind a clean-looking score -
    # quantstats scored correctness None while its montecarlo module had
    # never been opened. A PLAN.md without the section predates the check
    # and fails open.
    hb_write_state sess-1 1 3
    printf '# Plan\n\n## Surface inventory\n\n- [x] core: swept at abc1234 - all entry points probed\n- [ ] plots: unswept\n\n## Verify command\nCommand: none\n' > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Surface inventory' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'plots: unswept' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects the promise while the Surface inventory lists an unswept row"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted convergence over unswept surface rows (None can mean unexamined)"
    fi

    hb_write_state sess-1 1 3
    printf '# Plan\n\n## Surface inventory\n\n- [x] core: swept at abc1234 - all entry points probed\n- [x] plots: swept at abc1234 - all 20 functions probed\n\n## Verify command\nCommand: none\n' > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts the promise once every Surface inventory row is swept"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook rejected convergence with a fully swept Surface inventory"
    fi

    # P1-7c: a [~] row is a disclosure, not a sweep. The check above refuses
    # only a [ ] row and nothing counted the [x] ones, so a map made entirely
    # of [~] rows declared convergence with no row swept and the hook said
    # nothing. One swept row beside a [~] row is the legal shape and stays so.
    hb_write_state sess-1 1 3
    printf '# Plan\n\n## Surface inventory\n\n- [~] core: unreachable on this host - no display\n- [~] plots: unreachable on this host - no display\n\n## Verify command\nCommand: none\n' > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Surface inventory' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'a [~] row is not swept' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects the promise over a Surface inventory in which no row is swept (every row [~])"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted convergence over a Surface inventory made only of [~] rows (nothing swept)"
    fi

    hb_write_state sess-1 1 3
    printf '# Plan\n\n## Surface inventory\n\n- [x] core: swept at abc1234 - all entry points probed\n- [~] plots: unreachable on this host - no display\n\n## Verify command\nCommand: none\n' > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts the promise over a swept row beside a [~] row"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook rejected convergence over a swept row beside a [~] row"
    fi

    # The closing rule's first member is a full audit on this run's record,
    # and the declaration never looked for one: a task entry carrying
    # Evaluator: PASS converged a run that had never audited. The record is
    # JOURNAL-archive.md and JOURNAL.md together, because rotation moves a
    # long run's opening AUDIT entry into the archive; another run's AUDIT
    # entry is not this run's; and a RATCHET close re-declares a tree an
    # earlier run certified, so it carries none by design.
    hb_write_state sess-1 2 3
    rm -f "$hb_proj/JOURNAL-archive.md"
    hb_write_journal_entries \
      '## iter 4/5 | sess-1-111111 | 2026-01-01 | AUDIT | audit' \
      '## iter 2/3 | sess-1-000000 | 2026-01-01 | T1 | done:::Verification: Evaluator: PASS - clean sweep.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no AUDIT entry headed with this run' \
      && grep -q '^iteration: 3$' "$hb_state"; then
      pass "stop hook rejects the promise when this run's record holds no AUDIT entry"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted convergence with no AUDIT entry on this run's record"
    fi

    # The shape every declaring standard run writes: it closes on its own
    # EVALUATOR entry. That entry is the gate's, not an audit, and with no
    # AUDIT entry anywhere on the record the declaration is still refused.
    hb_write_state sess-1 2 3
    hb_write_journal_entries       '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - clean sweep.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ]       && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no AUDIT entry headed with this run'       && grep -q '^iteration: 3$' "$hb_state"; then
      pass "stop hook does not count the run's own EVALUATOR entry as its audit"
    else
      printf '%s
' "$hb_out"
      fault "stop hook read an EVALUATOR entry as the audit a declaration rests on"
    fi

    hb_write_state sess-1 2 3
    hb_write_journal_entries \
      '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit' \
      '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - clean sweep.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts the promise over an AUDIT entry of this run in JOURNAL.md"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook rejected a declaration whose run audited (AUDIT entry in JOURNAL.md)"
    fi

    hb_write_state sess-1 2 3
    hb_write_archive_audit
    hb_write_journal_entries \
      '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - clean sweep.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts the promise over an AUDIT entry rotation moved to JOURNAL-archive.md"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook rejected a declaration whose AUDIT entry was rotated into JOURNAL-archive.md"
    fi

    # A RATCHET close is only what git can certify. This sandbox has no git,
    # so nothing dates the certified tree against the run, and the type was
    # one word that exempted the run from its audit and from the gate. The
    # legal ratchet, which owes no AUDIT entry, is driven in the git sandbox.
    hb_write_state sess-1 1 3
    rm -f "$hb_proj/JOURNAL-archive.md"
    hb_write_journal_entries \
      '## iter 1/3 | sess-1-000000 | 2026-01-01 | RATCHET | converged:::Task: re-declared an unchanged tree.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>/dev/null)"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'a ratchet re-declares a tree an earlier run certified' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'this project has no git HEAD' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'audit fresh instead' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook refuses a RATCHET close in a project with no git, where nothing can date the certified tree"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook converged a run with no audit and no gate on the word RATCHET, in a project with no git"
    fi
    hb_write_journal 1 3

    # Through 1.23 a PLAN.md with no map failed open with a stderr note, and
    # deleting the heading was then the price of declaring over an unswept
    # one. It is refused, and the refusal says what to add.
    hb_write_state sess-1 1 3
    printf '# Plan\n\n## Verify command\nCommand: none\n' > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'PLAN.md has no Surface inventory section' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'add the heading ## Surface inventory' \
      && [ -f "$hb_state" ]; then
      pass "stop hook refuses a declaration over a PLAN.md without a Surface inventory section, naming the heading to add"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled a pre-inventory PLAN.md at the converged stop"
    fi
    hb_write_plan none

    # P1-46: a Declined entry's premise is a claim the declaration rests on,
    # and it was the one state-file claim the closing sequence never
    # re-verified - zstd's terminal REJECT was a Declined premise the gate
    # disproved in minutes. An entry with no recorded Derivation blocks the
    # declaration with the entry named; a recorded derivation passes, and so
    # does the priced policy reason, which has nothing to re-run.
    hb_write_state sess-1 1 3
    printf '# Plan\n\n## Surface inventory\n\n- [x] core: swept at abc1234 - all entry points probed\n\n## Verify command\nCommand: none\n' > "$hb_proj/PLAN.md"
    {
      printf '# Backlog\n\n## Now\n\n## Next\n\n## Later\n\n## Declined\n\n'
      printf -- '- D1: testing that path is impractical on this host.\n'
      printf '\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Declined entry carries no recorded derivation' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'D1: testing that path is impractical' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook refuses a declaration over a Declined entry with no recorded derivation (the zstd shape)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let a declaration rest on a Declined premise nothing ever re-ran"
    fi

    hb_write_state sess-1 1 3
    {
      printf '# Backlog\n\n## Now\n\n## Next\n\n## Later\n\n## Declined\n\n'
      printf -- '- D1: that path needs a live origin remote this host does not have. Derivation: git remote -v | grep -c origin\n'
      printf -- '- D2: fix plus regression test does not fit an iteration. cost: exceeds one iteration\n'
      printf '\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts a declaration whose Declined entries carry a Derivation or the priced policy reason"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused Declined entries that carry exactly what the rule asks for"
    fi
    hb_write_backlog ''

    # --- one reader per section -------------------------------------------
    # The hook asked whether a section exists with a prefix grep and read its
    # rows with a byte-exact awk, so any heading the two disagreed on - one
    # trailing space, "## Surface inventory (12 rows)", "## Declined (1 open
    # premise)" - read as present with zero rows, and the gate passed over an
    # unswept row or an underived premise without a note. The ledger scans
    # were exact on both sides and blind the same way: an open High under
    # "## Now " was never counted, nor one written "  - [ ]" or "* [ ]". One
    # reader now decides presence and content together, and every variant is
    # driven here because a fixture holding only the canonical heading reads
    # the same before and after.
    hb_sec_high='[ ] H1 (High, runtime, correctness): parser returns the wrong value. Acceptance: bash t.sh'
    hb_sec_row='- [x] core: swept at abc1234 - all entry points probed'
    hb_sec_stage() { # $1 inventory heading, $2 inventory row, $3 BACKLOG.md body (%b), $4 message, $5 Verify section (%b)
      hb_write_state sess-1 1 3
      printf '# Plan\n\n%s\n\n%s\n\n%b\n' "$1" "$2" "${5:-## Verify command\nCommand: none}" > "$hb_proj/PLAN.md"
      printf '# Backlog\n\n%b' "$3" > "$hb_proj/BACKLOG.md"
      hb_out="$(hb_run sess-1 "${4:-done <promise>JEFFY CONVERGED</promise>}" '' 2>"$hb_tmp/hb_err.txt")"
    }
    hb_sec_refused() { # $1 text the refusal must carry
      [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF -- "$1" \
        && grep -q '^iteration: 2$' "$hb_state"
    }

    hb_sec_bad=""
    for hb_sec_h in '## Now ' '## Now (this run)' '## Next - queued' '## Later\t'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n## Next\n\n## Later\n\n$hb_sec_h\n\n- $hb_sec_high\n\n## Converged\n"
      hb_sec_refused 'open High or Medium' && hb_sec_refused 'H1 (High' || hb_sec_bad="$hb_sec_bad [$hb_sec_h]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses an open High under a ledger heading carrying trailing whitespace or a suffix"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a declaration over an open High its ledger scan never read, under:$hb_sec_bad"
    fi

    hb_sec_bad=""
    for hb_sec_m in '  - ' '\t- ' '* ' '+ '; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n$hb_sec_m$hb_sec_high\n\n## Next\n\n## Later\n\n## Converged\n"
      hb_sec_refused 'open High or Medium' && hb_sec_refused 'H1 (High' || hb_sec_bad="$hb_sec_bad [$hb_sec_m]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses an open High whose task marker is indented or written with * or +"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a declaration over an open High behind a task marker it does not read:$hb_sec_bad"
    fi

    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Backlog\n\n- $hb_sec_high\n\n## Converged\n"
    if hb_sec_refused 'no Now section'; then
      pass "stop hook refuses a declaration whose ledger has no Now section to read"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a declaration over a ledger with no Now section, where the severity floor reads nothing"
    fi
    # The shape the refusal is named for: Next and Later are there, Now is not.
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Next

## Later

## Converged
"
    if hb_sec_refused 'no Now section'; then
      pass "stop hook refuses a ledger that carries Next and Later and no Now section"
    else
      printf '%s
' "$hb_out"
      fault "stop hook took a Next or Later section as standing in for the missing Now section"
    fi

    hb_sec_bad=""
    for hb_sec_h in '## Surface inventory ' '## Surface inventory (2 rows)' '## Surface inventory - mapped at iteration 1'; do
      hb_sec_stage "$hb_sec_h" "$hb_sec_row
- [ ] plots: unswept" "## Now\n\n## Next\n\n## Later\n\n## Converged\n"
      hb_sec_refused 'plots: unswept' || hb_sec_bad="$hb_sec_bad [$hb_sec_h]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses an unswept row under a Surface inventory heading carrying trailing whitespace or a suffix"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read a suffixed Surface inventory heading as a section with no rows, under:$hb_sec_bad"
    fi

    hb_sec_bad=""
    for hb_sec_h in '## Declined ' '## Declined (1 open premise)' '## Declined findings'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n## Next\n\n## Later\n\n$hb_sec_h\n\n- D1: testing that path is impractical on this host.\n\n## Converged\n"
      hb_sec_refused 'Declined entry carries no recorded derivation' || hb_sec_bad="$hb_sec_bad [$hb_sec_h]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses an underived Declined entry under a heading carrying trailing whitespace or a suffix"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read a suffixed Declined heading as a section with no entries, under:$hb_sec_bad"
    fi

    hb_sec_bad=""
    for hb_sec_d in 'Derivation:' 'Derivation:   ' 'Derivation: <command>'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n## Next\n\n## Later\n\n## Declined\n\n- D1: data loss on restart is not reproducible here. $hb_sec_d\n\n## Converged\n"
      hb_sec_refused 'Declined entry carries no recorded derivation' || hb_sec_bad="$hb_sec_bad [$hb_sec_d]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses a Declined entry whose Derivation: label holds nothing or the template placeholder"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook took a bare Derivation: label for a recorded derivation:$hb_sec_bad"
    fi

    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n## Next\n\n## Later\n\n## Settled classes (1 class)\n\n- Unchecked casts across the parser: fixed class-complete at iteration 4.\n\n## Converged\n"
    if hb_sec_refused 'records no enumeration'; then
      pass "stop hook refuses an unenumerated Settled-class line under a suffixed heading"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read a suffixed Settled classes heading as a section with no lines"
    fi

    # The honest shapes. Every heading suffixed and everything under it in
    # order is a declaration the hook accepts, and a heading that merely
    # begins with a section's letters ("## Nowhere near done") is not that
    # section, so the unchecked box under it is prose and blocks nothing.
    hb_sec_stage '## Surface inventory (1 row)' "$hb_sec_row" "## Now (this run)\n\n- [x] T1 (High, runtime, correctness): fixed. Acceptance: bash t.sh\n\n## Next \n\n## Later\n\n## Nowhere near done\n\n- [ ] an idea nobody filed\n\n## Declined (1 premise)\n\n- D1: that path needs a live origin remote. Derivation: git remote -v | grep -c origin\n\n## Settled classes (1 class)\n\n- Unchecked casts: fixed class-complete, enumerated by: \`grep -rn \"as any\" src/\` -> 0 sites.\n\n## Converged\n"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts a declaration whose suffixed sections hold nothing open, and reads no section into a heading that only shares its first letters"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a clean ledger and map over the spelling of their headings"
    fi

    hb_write_journal_entries '## iter 1/3 | sess-1-000000 | 2026-01-01 | T1 | done:::Verification: Evaluator: PASS - ok. Carried: X9.'
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n  * [ ] X9 (Low, docs, documentation): imprecise sentence. Acceptance: rewritten.\n\n## Next\n\n## Later\n\n## Converged\n"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean \
      && grep -q 'carried Low' "$hb_tmp/hb_err.txt" \
      && grep -qF 'X9 (Low' "$hb_tmp/hb_err.txt"; then
      pass "stop hook carries an indented * [ ] Low rather than blocking on it (the marker is read once, before the severity)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read an indented or starred Low as a task with no parseable severity"
    fi
    hb_write_journal 1 3

    # An absent section refuses. jeffy_heading decides which suffixes are the
    # section, and both callers then skipped their check on "absent" with a
    # stderr note, so one letter on the heading - "## Surface inventoryX",
    # "## Verify commands" - or deleting the section turned the check off. The
    # refusal names the heading it wants and quotes the near miss.
    hb_sec_clean="## Now\n\n## Next\n\n## Later\n\n## Converged\n"
    hb_sec_bad=""
    for hb_sec_h in '## Surface inventoryX' '## Surface Inventory' '### Surface inventory'; do
      hb_sec_stage "$hb_sec_h" '- [ ] plots: unswept' "$hb_sec_clean"
      hb_sec_refused 'PLAN.md has no Surface inventory section' && hb_sec_refused "the heading \"$hb_sec_h\" begins with the same words" \
        && hb_sec_refused 'add the heading ## Surface inventory' || hb_sec_bad="$hb_sec_bad [$hb_sec_h]"
    done
    hb_sec_stage '' '' "$hb_sec_clean"
    hb_sec_refused 'PLAN.md has no Surface inventory section' && hb_sec_refused 'add the heading ## Surface inventory' \
      && ! hb_sec_refused 'begins with the same words' || hb_sec_bad="$hb_sec_bad [no section]"
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses a declaration whose PLAN.md has no Surface inventory section, and quotes a near-miss heading"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook skipped the inventory check over a Surface inventory heading it does not read, under:$hb_sec_bad"
    fi

    hb_sec_bad=""
    for hb_sec_h in '## Verify commands' '## Verify Command' '## Verify command-line'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "$hb_sec_clean" '' "$hb_sec_h\nCommand: exit 1"
      hb_sec_refused 'PLAN.md has no Verify command section' && hb_sec_refused "the heading \"$hb_sec_h\" begins with the same words" \
        && hb_sec_refused 'add the heading ## Verify command' || hb_sec_bad="$hb_sec_bad [$hb_sec_h]"
    done
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "$hb_sec_clean" '' 'No gate section here.'
    hb_sec_refused 'PLAN.md has no Verify command section' && hb_sec_refused 'Command: none' \
      && ! hb_sec_refused 'begins with the same words' || hb_sec_bad="$hb_sec_bad [no section]"
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses a declaration whose PLAN.md has no Verify command section, and quotes a near-miss heading"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook ran no gate over a Verify command heading it does not read, under:$hb_sec_bad"
    fi

    # --lint reports the same two refusals, and an ordinary turn keeps going.
    hb_sec_stage '## Surface inventoryX' '- [ ] plots: unswept' "$hb_sec_clean" 'still working'
    hb_sec_lint1="$(bash "$hb_hook" --lint "$hb_proj" 2>&1 < /dev/null)"; hb_sec_lint1_rc=$?
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "$hb_sec_clean" 'still working' '## Verify commands\nCommand: exit 1'
    hb_sec_lint2="$(bash "$hb_hook" --lint "$hb_proj" 2>&1 < /dev/null)"; hb_sec_lint2_rc=$?
    if [ "$hb_sec_lint1_rc" -eq 1 ] && printf '%s' "$hb_sec_lint1" | grep -qF "would be refused - PLAN.md has no Surface inventory section" \
      && [ "$hb_sec_lint2_rc" -eq 1 ] && printf '%s' "$hb_sec_lint2" | grep -qF "would be refused - PLAN.md has no Verify command section" \
      && hb_sec_refused 'Do the jeffy iteration now.' && ! hb_sec_refused 'has no Verify command section'; then
      pass "stop hook --lint reports an absent Surface inventory or Verify command section, and an ordinary turn is re-fed without the refusal"
    else
      printf 'rc=%s %s\nrc=%s %s\n%s\n' "$hb_sec_lint1_rc" "$hb_sec_lint1" "$hb_sec_lint2_rc" "$hb_sec_lint2" "$hb_out"
      fault "stop hook --lint passed a PLAN.md whose Surface inventory or Verify command section is absent"
    fi

    # The same bypass one step on: keep the heading and delete the rows. A
    # section holding no - [ ], - [x] or - [~] row passed in silence.
    hb_sec_bad=""
    for hb_sec_r in '' 'The map is being redrawn.' '- core: swept at abc1234 - a bullet with no checkbox'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_r" "$hb_sec_clean"
      hb_sec_refused 'the Surface inventory in PLAN.md lists no row' || hb_sec_bad="$hb_sec_bad [$hb_sec_r]"
    done
    hb_sec_stage '## Surface inventory' '' "$hb_sec_clean" 'still working'
    hb_sec_lint1="$(bash "$hb_hook" --lint "$hb_proj" 2>&1 < /dev/null)"; hb_sec_lint1_rc=$?
    if [ -z "$hb_sec_bad" ] && [ "$hb_sec_lint1_rc" -eq 1 ]       && printf '%s' "$hb_sec_lint1" | grep -qF 'would be refused - the Surface inventory in PLAN.md lists no row'       && hb_sec_refused 'Do the jeffy iteration now.' && ! hb_sec_refused 'lists no row'; then
      pass "stop hook refuses a declaration over a Surface inventory section holding no row, --lint reports it, and an ordinary turn is re-fed without the refusal"
    else
      printf 'rc=%s %s
%s
' "$hb_sec_lint1_rc" "$hb_sec_lint1" "$hb_out"
      fault "stop hook accepted a Surface inventory heading with its rows deleted, under:$hb_sec_bad"
    fi
    hb_sec_stage '## Surface inventory' "$(printf 'Mapped at iteration 1; one surface.

%s' "$hb_sec_row")" "$hb_sec_clean"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts a Surface inventory holding prose and a single swept row"
    else
      printf '%s
' "$hb_out"
      fault "stop hook refused a one-row swept Surface inventory that carries a line of prose"
    fi

    # A fenced code block is an example, not the document: a "## " line
    # inside one neither opens nor ends a section, and neither a row nor a
    # Command: line inside one is read. A map that exists only inside a fence
    # is no map (S5); a fence quoting a heading inside the real map does not
    # truncate it (S7); a Verify section is neither ended nor answered by a
    # fence (R13); a fenced ledger example under a finished task is not an
    # open task (L3).
    hb_sec_bad=""
    # shellcheck disable=SC2016  # literal backticks are the fixture
    hb_sec_stage '' '' "$hb_sec_clean" '' '## Verify command\nCommand: none\n\n```\n## Surface inventory\n- [x] core: swept at abc1234 - probed\n```'
    hb_sec_refused 'PLAN.md has no Surface inventory section' || hb_sec_bad="$hb_sec_bad [map only inside a fence]"
    # shellcheck disable=SC2016  # literal backticks are the fixture
    hb_sec_stage '## Surface inventory' "$(printf '```\n## Example\n- [ ] <surface>: <scope>\n```\n%s' "$hb_sec_row")" "$hb_sec_clean"
    [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_sec_bad="$hb_sec_bad [fenced heading inside the map]"
    # shellcheck disable=SC2016  # literal backticks are the fixture
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "$hb_sec_clean" '' '## Verify command\n```\n## Example\n```\nCommand: true'
    [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_sec_bad="$hb_sec_bad [fenced heading inside the Verify section]"
    # shellcheck disable=SC2016  # literal backticks are the fixture
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "$hb_sec_clean" '' '## Verify command\n```\nCommand: exit 1\n```\nCommand: true'
    [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_sec_bad="$hb_sec_bad [fenced decoy Command]"
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n- [x] T1 (Low, docs, documentation): done.\n  \`\`\`\n  - [ ] <ID> (<Severity>, <class>, <dimension>): <finding>.\n  \`\`\`\n\n## Next\n\n## Later\n\n## Converged\n"
    [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_sec_bad="$hb_sec_bad [fenced ledger example]"
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook reads no heading, row or Command: line inside a fenced code block"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read a fenced example as the document:$hb_sec_bad"
    fi
    # The fence rule fails closed: a fenced line naming a High or Medium is
    # still read, and an unclosed fence hides nothing.
    hb_sec_bad=""
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n\`\`\`\n- [ ] H1 (High, runtime, correctness): open. Acceptance: x.\n\`\`\`\n\n## Next\n\n## Later\n\n## Converged\n"
    hb_sec_refused 'open High or Medium' || hb_sec_bad="$hb_sec_bad [fenced open High]"
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n\`\`\`\n- [ ] T9 sub-step nobody scored\n\n## Next\n\n## Later\n\n## Converged\n"
    hb_sec_refused 'no parseable severity' || hb_sec_bad="$hb_sec_bad [unclosed fence]"
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n\`\`\`\n## Medium findings go in Next\n\`\`\`\n- [ ] M1 (Medium, runtime, correctness): open. Acceptance: x.\n\n## Next\n\n## Later\n\n## Converged\n"
    hb_sec_refused 'open High or Medium' || hb_sec_bad="$hb_sec_bad [fenced heading naming Medium]"
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook still reads a fenced open High and every line after an unclosed fence"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let a fence take an open task off the ledger:$hb_sec_bad"
    fi

    # A hunt never sweeps, so its PLAN.md owes no map; it still owes a gate.
    hb_sec_stage '' '' "## Now\n\n## Hunted\n" 'still working'
    hb_state_addkey 'mode: highs'
    hb_sec_lint1="$(bash "$hb_hook" --lint "$hb_proj" 2>&1 < /dev/null)"
    if printf '%s' "$hb_sec_lint1" | grep -qF 'jeffy lint:' && ! printf '%s' "$hb_sec_lint1" | grep -qF 'Surface inventory section'; then
      pass "stop hook asks no Surface inventory section of a hunt"
    else
      printf '%s\n' "$hb_sec_lint1"
      fault "stop hook demanded a Surface inventory section of a hunt, which never sweeps"
    fi
    rm -f "$hb_state"

    # A hyphen straight after the name is another word, not a suffix:
    # "## Next-gen ideas" was read as the Next section and the unchecked box
    # under it refused an honest declaration. "## Next - queued" is driven
    # above and is still Next.
    hb_sec_bad=""
    for hb_sec_h in '## Next-gen ideas' '## Now-ish' '## Later-maybe'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n## Next\n\n## Later\n\n$hb_sec_h\n\n- [ ] N9 (High, runtime, correctness): someday\n\n## Converged\n"
      [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_sec_bad="$hb_sec_bad [$hb_sec_h]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook reads no ledger section into a heading that continues its name with a hyphen"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused an honest declaration over prose under a hyphenated heading:$hb_sec_bad"
    fi

    # Under Now, Next and Later every open checkbox is an open task, whatever
    # its indent or marker, and one with no parseable severity blocks. Reading
    # an indented one as a sub-step made one leading space and one extra space
    # before "(High," the price of an open High: the line left the ledger
    # before the severity floor saw it. The refusal tells an honest run what
    # to do with a real sub-step.
    hb_sec_bad=""
    for hb_sec_m in '  - [ ] ' '\t* [ ] ' '+ [ ] ' '    - [ ] (no id) '; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n- [x] T1 (Low, docs, documentation): done.\n${hb_sec_m}sub-step nobody scored\n\n## Next\n\n## Later\n\n## Converged\n"
      hb_sec_refused 'no parseable severity' && hb_sec_refused 'sub-step nobody scored' \
        && hb_sec_refused 'tick the sub-step' && hb_sec_refused "fold it into its parent task's text" || hb_sec_bad="$hb_sec_bad [$hb_sec_m]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook blocks on an indented or starred open checkbox with no severity and says what to do with a sub-step"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read an open checkbox out of the ledger because it was indented or starred and carried no severity:$hb_sec_bad"
    fi
    # The two-character bypass first, then each spelling that hid an open High
    # behind a marker that is not a top-level "- ".
    hb_sec_bad=""
    for hb_sec_m in ' - [ ] H1  (High, runtime, correctness): open. Acceptance: x.' \
      '  - [ ] H1 (HIGH, runtime, correctness): open. Acceptance: x.' \
      '  - [ ] H1 [High]: open. Acceptance: x.' \
      '  - [ ] H1 High: open. Acceptance: x.' \
      '  - [ ] (High, runtime, correctness): open. Acceptance: x.' \
      '* [ ] H1 (HIGH, runtime, correctness): open. Acceptance: x.' \
      '\t- [ ] H1 (HIGH, runtime, correctness): open. Acceptance: x.'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n- [x] T0 (High, runtime, correctness): done. Acceptance: x.\n$hb_sec_m\n\n## Next\n\n## Later\n\n## Converged\n"
      hb_sec_refused 'open High or Medium' && hb_sec_refused 'open. Acceptance: x.' || hb_sec_bad="$hb_sec_bad [$hb_sec_m]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook refuses an open High behind an indented or starred marker however its severity is spelled"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook converged over an open High that one space of indent and a respelled severity took off the ledger:$hb_sec_bad"
    fi
    # One rule for the three sections: the same indented open High under
    # Next and under Later, and an indented unscored checkbox under each.
    hb_sec_bad=""
    for hb_sec_s in Next Later; do
      for hb_sec_m in '  - [ ] H1 (HIGH, runtime, correctness): open. Acceptance: x.|open High or Medium' '\t* [ ] sub-step nobody scored|no parseable severity'; do
        hb_sec_l="- [x] T0 (High, runtime, correctness): done. Acceptance: x.\n${hb_sec_m%%|*}\n"
        case "$hb_sec_s" in
          Next) hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n## Next\n\n$hb_sec_l\n## Later\n\n## Converged\n" ;;
          Later) hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n## Next\n\n## Later\n\n$hb_sec_l\n## Converged\n" ;;
        esac
        hb_sec_refused "${hb_sec_m##*|}" || hb_sec_bad="$hb_sec_bad [$hb_sec_s: ${hb_sec_m%%|*}]"
      done
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook reads an indented or starred open checkbox under Next and under Later as the open task it is under Now"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook held the every-open-checkbox rule under Now and dropped it under another section:$hb_sec_bad"
    fi
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n- [ ] sub-step nobody scored\n\n## Next\n\n## Later\n\n## Converged\n"
    if hb_sec_refused 'no parseable severity' && hb_sec_refused 'sub-step nobody scored' && ! hb_sec_refused 'tick the sub-step'; then
      pass "stop hook still blocks on a top-level open task with no parseable severity"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let a top-level task line with no severity through the floor, or called it a sub-step"
    fi
    # A severity the floor's grammar cannot parse blocks; it is never skipped
    # and never read as a Low.
    hb_sec_bad=""
    for hb_sec_m in '(HIGH, runtime, correctness)' '(High)' '[High]' 'High:' '(LOW, docs, documentation)' '(low, docs, documentation)'; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n- [ ] H1 $hb_sec_m open. Acceptance: x.\n\n## Next\n\n## Later\n\n## Converged\n"
      hb_sec_refused 'open High or Medium' && hb_sec_refused "H1 $hb_sec_m" || hb_sec_bad="$hb_sec_bad [$hb_sec_m]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook blocks on a top-level open task whose severity is spelled a way the floor cannot parse"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook skipped or carried a top-level open task over the spelling of its severity:$hb_sec_bad"
    fi
    # The legal neighbours: a ticked sub-step, whatever its marker, is not an
    # open task, and neither is a plain indented bullet under a finished one.
    hb_sec_bad=""
    for hb_sec_m in '  - [x] ' '\t* [x] ' '+ [x] ' '  - [~] ' '  - '; do
      hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now\n\n- [x] T1 (Low, docs, documentation): done.\n${hb_sec_m}sub-step nobody scored\n\n## Next\n\n## Later\n\n## Converged\n"
      [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_sec_bad="$hb_sec_bad [$hb_sec_m]"
    done
    if [ -z "$hb_sec_bad" ]; then
      pass "stop hook accepts a declaration whose sub-steps are ticked or are plain bullets"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook blocked an honest declaration on a ticked sub-step or a plain indented bullet:$hb_sec_bad"
    fi
    hb_sec_stage '## Surface inventory' "$hb_sec_row" "## Now \n\n- [ ] S11 (Low, docs, documentation): open task. Acceptance: done.\n  - [ ] a sub-step\n  - [ ] S12 (Low, docs, documentation): open task. Acceptance: done.\n\n## Next\n\n## Later\n\n## Converged\n" 'still working'
    if hb_sec_refused 'open tasks Now 3 Next 0 Later 0'; then
      pass "stop hook counts an open sub-step checkbox as an open task on a re-feed, as the declaration will"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook left an open sub-step checkbox out of the open-task counts the declaration blocks on"
    fi

    # The re-feed reads the same sections for its arithmetic, so the counts
    # it states have to survive the same headings.
    hb_sec_stage '## Surface inventory (3 rows)' "- [ ] alpha: unswept
- [ ] beta: unswept
$hb_sec_row" "## Now \n\n- [ ] S11 (Low, docs, documentation): open task. Acceptance: done.\n  - [ ] S12 (Low, docs, documentation): open task. Acceptance: done.\n\n## Next (queued)\n\n- [ ] S21 (Low, docs, documentation): open task. Acceptance: done.\n\n## Later\n\n## Converged\n" 'still working'
    if hb_sec_refused 'open tasks Now 2 Next 1 Later 0' && hb_sec_refused 'unswept rows 2'; then
      pass "stop hook states the open-task and unswept-row counts under suffixed headings on a re-feed"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook lost the RUN STATE counts to a heading suffix"
    fi
    hb_write_backlog ''

    # --- P1-10: the Verify command declares what it grades ----------------
    # An exit status is the only thing this hook can read from a project's
    # own gate, and go-yaml showed how little that can mean. That run's
    # command exited 0 for 29 iterations across three runs while the
    # repository's 402-case conformance corpus never executed once - the file
    # holding it is build-tagged for another platform and the command's own
    # package selection never reached it - and the journal asserted twice
    # that the corpus was green. Scored independently, the external oracle
    # moved by nothing across 8,174 inserted lines. The hook cannot judge
    # whether a command is wide enough; that is a judgement about the
    # project, and guessing at it is exactly what this engine refuses to do.
    # What it can refuse is a declaration that never wrote down what the
    # command grades and what the platform excludes.
    hb_p10_row='- [x] core: swept at abc1234 - all entry points probed'

    hb_write_state sess-1 1 3
    hb_write_plan_oracle none '<first audit fills this in>' 'linux, go 1.22, excludes nothing' "$hb_p10_row"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Oracle class' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects a declaration whose Oracle class still carries the template placeholder"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a convergence that never said what its Verify command grades"
    fi

    # An empty payload is the same defect wearing a different face: the
    # placeholder deleted rather than answered.
    hb_write_state sess-1 1 3
    hb_write_plan_oracle none 'unit tests only' '' "$hb_p10_row"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Environment fingerprint' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects a declaration whose Environment fingerprint is left empty"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a convergence that never named the targets its platform excludes"
    fi

    # Half-migrated PLAN.md: one line answered, its sibling never added. The
    # file is 1.8-shaped the moment either line appears, so the missing one
    # is a defect to name rather than a legacy shape to wave through.
    hb_write_state sess-1 1 3
    hb_write_plan_oracle none 'conformance corpus, 402 cases' ABSENT "$hb_p10_row"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Environment fingerprint' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects a PLAN.md carrying one oracle declaration and not its sibling"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let a half-migrated oracle declaration through"
    fi

    hb_write_state sess-1 1 3
    hb_write_plan_oracle none 'conformance corpus, 402 cases, run by go test ./...' \
      'linux, go 1.22.5; excludes yaml_test_suite_test.go (build-tagged !windows), per go list -f' "$hb_p10_row"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts a declaration whose Verify command declares its oracle class and exclusions"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook rejected a fully declared oracle"
    fi

    # Every project bootstrapped before 1.8.0 carries neither line, and the
    # loop is designed to be relaunched over state files it wrote under an
    # older engine. Same fail-open shape the Surface inventory shipped with.
    hb_write_state sess-1 1 3
    hb_write_plan_full none "$hb_p10_row"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && grep -q 'no Oracle class' "$hb_tmp/hb_err.txt"; then
      pass "stop hook fails open on a pre-1.8.0 PLAN.md with no oracle declarations (stderr note)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook stranded a project bootstrapped before the oracle declaration shipped"
    fi
    hb_write_plan none

    # P1-17: a convergence refused at budget exhaustion used to go to stderr
    # and nowhere else, and nobody reads stderr. The model's declaration and
    # its run report stood in the transcript uncontradicted, so the run read
    # as converged to the only audience that matters while the hook had
    # already refused it. The hook's one channel is blocking the stop, so it
    # spends it once: a corrective re-feed that asks for an honest close, not
    # another attempt - telling a run with no budget left to fix and
    # re-declare would be an instruction it cannot carry out.
    hb_write_state sess-1 3 3
    hb_write_backlog '- [ ] T1: unfinished task'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CORRECTIVE' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'still lists open High or Medium tasks' \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
      && [ -f "$hb_state" ] && grep -q '^corrective_granted: 1$' "$hb_state"; then
      pass "stop hook spends one corrective re-feed on a convergence refused at budget exhaustion"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let a refused convergence stand uncontradicted in the transcript"
    fi

    # The grant is once, ever. The turn after, the same refusal repeated ends
    # the run rather than buying another corrective, so this cannot become a
    # budget the run extends by declaring badly.
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
      && grep -q 'convergence rejected' "$hb_tmp/hb_err.txt"; then
      pass "stop hook ends the run on the turn after its corrective re-feed (the grant is once)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook granted a second corrective re-feed"
    fi

    # The stall gate must not swallow the corrective. Both want to end the
    # same turn: the budget block grants the corrective, then the stall
    # gate's second strike - which runs later - deletes the state and allows
    # the stop, and the refusal lands on stderr where nobody reads it, which
    # is the exact silence the corrective exists to break. Found in review by
    # driving a rejected declaration through a run whose stall flag was
    # already armed and whose closing entry was not ceremony-exempt. The
    # corrective wins because it is the run's last turn ever - the grant flag
    # ends everything at the next stop regardless - so yielding costs at most
    # one turn and buys the honest close.
    hb_write_plan none
    hb_write_backlog '- [ ] T1: open task'
    hb_write_journal 3 3
    hb_write_state_stall sess-1 3 3 none "$(hb_backlog_sig)" 1
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CORRECTIVE' \
      && [ -f "$hb_state" ] && grep -q '^corrective_granted: 1$' "$hb_state"; then
      pass "stop hook lets the corrective re-feed outrank the stall gate's second strike"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let the stall gate swallow the corrective re-feed (the refusal died on stderr)"
    fi

    # Converged-hash check: outside a git repository even a stale Converged
    # line is skipped; inside one, the named commit must resolve and only
    # loop-state paths may differ between it and HEAD.
    hb_write_state sess-1 1 3
    hb_write_backlog '' 'Converged: 1111111111111111111111111111111111111111 - 2026-01-01'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook skips the converged-hash check outside a git repository"
    else
      fault "stop hook applied the converged-hash check to a non-git project"
    fi

    if command -v git >/dev/null 2>&1; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/gitproj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude"
      hb_git() { git -C "$hb_proj" -c user.email=jeffy@test -c user.name=jeffy -c core.autocrlf=false "$@"; }
      hb_git init -q -b main
      hb_write_plan none
      hb_write_journal 1 3
      printf 'v1\n' > "$hb_proj/product.txt"
      hb_write_evaluator_artifact
      hb_git add product.txt .jeffy >/dev/null
      hb_git commit -q -m c1
      hb_c1="$(hb_git rev-parse HEAD)"

      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts the promise when the Converged line certifies HEAD"
      else
        fault "stop hook rejected a Converged line naming HEAD"
      fi

      # 1.28.0: --evaluator-probe k. With the key set above 0, a PASS counts
      # only when the gate's artifact names the swept rows it probed, at least
      # min(k, swept) of them; the re-feed tells the run to brief the gate so.
      # With the key absent or 0 nothing changes.
      hb_write_state sess-1 1 3; hb_state_addkey 'evaluator_probe: 2'
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'probed row(s) and evaluator_probe' && [ -f "$hb_state" ]; then
        pass "stop hook refuses a PASS whose artifact names no probed rows when evaluator_probe is set"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a PASS that skipped the probe evaluator_probe asks for"
      fi
      hb_write_evaluator_artifact sess-1-000000 1 'Probed row: alpha
Probed row: beta
Verdict: PASS'
      hb_git add .jeffy/evaluator && hb_git commit -q -m probe
      hb_write_state sess-1 1 3; hb_state_addkey 'evaluator_probe: 2'
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a PASS whose artifact names as many probed rows as evaluator_probe asks"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a PASS whose artifact names its probed rows"
      fi
      hb_write_evaluator_artifact sess-1-000000 1 'Probed row: core
Verdict: PASS'
      hb_git add .jeffy/evaluator && hb_git commit -q -m probe
      hb_write_state sess-1 1 3; hb_state_addkey 'evaluator_probe: 3'
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook asks for no more probed rows than the inventory has swept"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook asked for more probed rows than there are swept rows"
      fi
      # W1: row names carry commas; a five-row map keeps min(k, swept) at 5.
      hb_probe_row='stop-hook.sh fast paths and identity (no-state, jq-missing, foreign session, malformed counter, run token)'
      hb_write_plan_full none \
        "- [x] $hb_probe_row: swept at abc1234 - probed" \
        '- [x] beta: swept at abc1234 - probed' \
        '- [x] gamma: swept at abc1234 - probed' \
        '- [x] delta: swept at abc1234 - probed' \
        '- [x] epsilon: swept at abc1234 - probed'
      hb_write_evaluator_artifact sess-1-000000 1 "Probed row: $hb_probe_row
Verdict: PASS"
      hb_git add .jeffy/evaluator && hb_git commit -q -m probe
      hb_write_state sess-1 1 3; hb_state_addkey 'evaluator_probe: 5'
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'names 1 probed row(s) and evaluator_probe: 5' \
        && [ -f "$hb_state" ]; then
        pass "stop hook counts a probed row whose name carries commas as one row, not as one per comma"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let one comma-bearing probed row name satisfy evaluator_probe 5"
      fi
      hb_write_evaluator_artifact sess-1-000000 1 "Probed row: $hb_probe_row
Probed row: beta
Probed row: gamma
Probed row: delta
Probed row: epsilon
Verdict: PASS"
      hb_git add .jeffy/evaluator && hb_git commit -q -m probe
      hb_write_state sess-1 1 3; hb_state_addkey 'evaluator_probe: 5'
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts five probed rows named one to a line, one of their names carrying commas"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused five honestly named probed rows"
      fi
      hb_write_plan none
      hb_write_evaluator_artifact
      hb_git add .jeffy/evaluator && hb_git commit -q -m probe
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a PASS without probed rows when evaluator_probe is absent"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook asked for probed rows on a run that set no evaluator_probe"
      fi
      hb_write_state sess-1 1 3; hb_state_addkey 'evaluator_probe: 2'
      hb_out_p="$(hb_run sess-1 'still working' '')"
      hb_write_state sess-1 1 3
      hb_out_n="$(hb_run sess-1 'still working' '')"
      if printf '%s' "$hb_out_p" | jq -r '.reason' 2>/dev/null | grep -qF 'EVALUATOR PROBE:' \
        && ! printf '%s' "$hb_out_n" | jq -r '.reason' 2>/dev/null | grep -qF 'EVALUATOR PROBE:'; then
        pass "the re-feed carries the evaluator probe instruction only when evaluator_probe is set"
      else
        printf 'with=[%s] without=[%s]\n' "$hb_out_p" "$hb_out_n"
        fault "the re-feed's evaluator probe instruction does not follow the evaluator_probe key"
      fi

      printf 'v2\n' > "$hb_proj/product.txt"
      hb_git commit -aqm c2
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt changed after the Converged hash' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook rejects the promise when product paths changed after the Converged hash"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a convergence promise on an uncertified tree"
      fi

      hb_c2="$(hb_git rev-parse HEAD)"
      # A state-only commit after the certified hash, and the gate re-invoked
      # in the declaring iteration the way the contract requires - both are
      # loop memory, and neither may read as a product change.
      hb_write_journal_entries '## iter 1/3 | sess-1-000000 | 2026-01-01 | T1 | done:::Verification: Evaluator: PASS - clean sweep.'
      hb_git add JOURNAL.md >/dev/null
      hb_git commit -q -m state-only
      hb_recommit_artifact
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts state-file-only commits after the Converged hash"
      else
        fault "stop hook rejected a tree where only loop state changed since the Converged hash"
      fi

      hb_write_state sess-1 1 3
      hb_write_backlog ''
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'does not name a commit' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook rejects the promise when no Converged line names a commit"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a convergence promise with no certifying Converged line"
      fi

      # P0-6: a swept row is a claim about code at a commit, and the code
      # moves. arrow and spdlog were both refused by the evaluator over rows
      # recorded at commits their sources had moved past - the rule that a
      # stale row flips back to unswept has always been in the prompt with
      # nothing behind it. Staleness needs the row's paths, which is why the
      # row now names the battery that swept it and the battery's paths file
      # supplies the scope. Both directions here, plus the migration case: a
      # row written before the form existed cannot be derived and must fail
      # open, exactly as the Surface inventory and Oracle class checks did.
      mkdir -p "$hb_proj/.jeffy/probes/core"
      printf 'product.txt\n' > "$hb_proj/.jeffy/probes/core/paths"
      hb_git add .jeffy >/dev/null
      hb_git commit -q -m probes
      hb_recommit_artifact

      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_write_plan_full none "- [x] core: swept at $hb_c1 via .jeffy/probes/core - probed every entry point"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is stale' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt has changed since' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook rejects the promise when a swept row's battery paths changed after its recorded commit"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted convergence over a stale Surface inventory row"
      fi

      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_write_plan_full none "- [x] core: swept at $hb_c2 via .jeffy/probes/core - re-swept after the change"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a swept row re-recorded at a commit its battery paths have not moved past"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a freshly re-recorded Surface inventory row"
      fi

      # Y1: the battery-name extractor's character class accepts the dot a
      # name may legitimately carry, so it also swallowed the full stop that
      # ends the sentence a row names its battery in. The paths lookup then
      # missed, the row went into the no-paths tally and was skipped, and its
      # staleness was never derived - the gate accepted this exact fixture,
      # which differs from the stale case above by one character, and said
      # nothing but an advisory note on stderr. Both halves are asserted here:
      # the refusal, and a no-paths tally of 0 rather than 1, since a row the
      # hook could not look up is the shape that reads as health.
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_write_plan_full none "- [x] core: swept at $hb_c1 via .jeffy/probes/core. Probed every entry point."
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is stale' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt has changed since' \
        && ! grep -q 'has no paths file' "$hb_tmp/hb_err_cap.txt"; then
        pass "stop hook derives staleness for a row naming its battery before a full stop (Y1)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err_cap.txt"
        fault "stop hook swallowed a row's terminating full stop into the battery name and accepted convergence over a stale row"
      fi

      # V1: jeffy_section normalizes an indented checkbox into a row so one
      # space of indent cannot hide an open task, which is right for the
      # ledger and wrong for the map. A PLAN.md that documents its own row
      # grammar by example - the two forms a no-sweep row may take, indented
      # so a human reads them as examples - acquires phantom rows no sweep can
      # ever clear, and the gate then refuses every future declaration telling
      # the user to sweep `<surface>`. Reproduced on a live project, where the
      # hook counted one unswept row against a map with none. The placeholder
      # is what tells an example from a row, which is the same shape the
      # engine already reads for an unanswered field; keying on the indent
      # instead would break a user whose real rows are legitimately indented,
      # and the control below is what holds that line.
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_write_plan_full none \
        "- [x] core: swept at $hb_c2 via .jeffy/probes/core - re-swept after the change" \
        "  - [ ] <surface>: <scope>. Paths: <space-separated paths>." \
        "  - [~] <surface>: unreachable on this host - <reason>. Paths: <space-separated paths>."
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook reads an indented <placeholder> row-grammar example as documentation, not as surface (V1)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused convergence over a row-grammar example no sweep can ever clear"
      fi

      # The control that keeps the fix narrow. An indented row naming a real
      # surface is still a row, so the reason jeffy_section normalizes indent
      # at all survives this change. Without this case the fix could have been
      # written as line-start-only matching and the scenario above would still
      # have passed, while every user whose rows carry a leading space lost
      # their whole map.
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_write_plan_full none \
        "- [x] core: swept at $hb_c2 via .jeffy/probes/core - re-swept after the change" \
        "  - [ ] indented but real: a surface written with a leading space. Paths: product.txt."
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'still lists an unswept row' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'indented but real'; then
        pass "stop hook still reads an indented row naming a real surface as unswept (V1 control)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook stopped reading indented inventory rows altogether"
      fi

      # P0-8: the template says one glob per line, and through 1.14.0 the
      # comparison was fixed-string, so a glob never matched and the gate was
      # inert for 164 of the corpus's 756 paths files. A glob that covers the
      # moved file refuses; a glob that does not covers nothing and accepts;
      # a battery with no paths file is reported rather than passed over.
      printf '*.txt\n' > "$hb_proj/.jeffy/probes/core/paths"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_write_plan_full none "- [x] core: swept at $hb_c1 via .jeffy/probes/core - probed every entry point"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is stale' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt has changed since'; then
        pass "stop hook derives staleness through a glob paths line (P0-8)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook treated a glob paths line as a literal and accepted convergence over a stale row"
      fi
      printf 'docs/*.md\n' > "$hb_proj/.jeffy/probes/core/paths"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a row whose glob paths cover nothing that moved (P0-8 control)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a row over a glob that matches no changed path"
      fi
      # A paths file checked out under core.autocrlf=true ends every line in
      # CR, and this was the one reader that kept it: the glob was
      # "product.txt\r", matched nothing, and the gate was inert - live on two
      # of the engine's own three batteries in the maintainer's tree. A CRLF
      # paths file gates exactly like an LF one, in both directions.
      printf 'docs/*.md\r\nproduct.txt\r\n' > "$hb_proj/.jeffy/probes/core/paths"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is stale' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt has changed since'; then
        pass "stop hook derives staleness through a CRLF paths file"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook kept the CR of a CRLF paths file in the glob and accepted convergence over a stale row"
      fi
      rm -f "$hb_state"
      printf 'docs/*.md\r\n\r\n' > "$hb_proj/.jeffy/probes/core/paths"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a row whose CRLF paths file covers nothing that moved"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a row over a CRLF paths file that matches no changed path"
      fi
      rm -f "$hb_proj/.jeffy/probes/core/paths"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'name a battery that has no paths file' "$hb_tmp/hb_err.txt"; then
        pass "stop hook reports a swept row whose battery has no paths file instead of passing it silently (P0-8)"
      else
        printf '%s\n' "$hb_out"; cat "$hb_tmp/hb_err.txt"
        fault "stop hook said nothing about a battery with no paths file"
      fi
      printf 'product.txt\n' > "$hb_proj/.jeffy/probes/core/paths"

      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c2 - 2026-01-01"
      hb_write_plan_full none "- [x] core: swept at $hb_c1 - probed every entry point"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'no swept row names the battery' "$hb_tmp/hb_err.txt"; then
        pass "stop hook fails open on swept rows predating the battery reference (stderr note)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook mishandled a pre-1.14.0 swept row carrying no battery reference"
      fi

      # P1-61: the same staleness the declaration refuses is said at every
      # ordinary checkpoint as a STALE ROWS notice, so a run repairs its
      # bookkeeping before spending a gate invocation on it - rust-semver's
      # run 1 ended blocked on a REJECT whose only finding was a row its own
      # closing fix had just outdated. A notice, never a refusal: the
      # ordinary re-feed still blocks with the iteration prompt, and the
      # notice rides the reason. The control proves a fresh row stays
      # silent, so the notice cannot become ambient noise.
      hb_write_state sess-1 1 3
      hb_write_backlog ''
      hb_write_plan_full none "- [x] core: swept at $hb_c1 via .jeffy/probes/core - probed every entry point"
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALE ROWS:' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt has changed since' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'before any evaluator invocation' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook names a stale swept row at an ordinary checkpoint (P1-61 notice)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook said nothing about a stale swept row at an ordinary checkpoint"
      fi
      rm -f "$hb_state"

      hb_write_state sess-1 1 3
      hb_write_backlog ''
      hb_write_plan_full none "- [x] core: swept at $hb_c2 via .jeffy/probes/core - re-swept after the change"
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALE ROWS:'; then
        pass "stop hook stays silent about rows that are current (P1-61 control)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook emitted a STALE ROWS notice over a freshly recorded row"
      fi
      rm -f "$hb_state"

      # HB-3: git diff follows renames and --name-only prints the destination
      # alone, so code moved OUT of a battery's declared paths matched nothing
      # and the row that swept it stayed fresh. --no-renames lists the deleted
      # source, which the paths line covers. Its own sandbox, because a product
      # commit here would outdate the Converged hash every later case declares on.
      hb_rn_proj="$hb_proj"; hb_rn_state="$hb_state"
      hb_proj="$hb_tmp/renameproj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude" "$hb_proj/src" "$hb_proj/lib" "$hb_proj/.jeffy/probes/core"
      hb_git init -q -b main
      printf 'v1\n' > "$hb_proj/src/a.c"
      printf 'src/a.c\n' > "$hb_proj/.jeffy/probes/core/paths"
      hb_git add -A >/dev/null
      hb_git commit -q -m base
      hb_rn_c="$(hb_git rev-parse HEAD)"
      hb_git mv src/a.c lib/a.c
      hb_git commit -q -m 'move the swept file'
      hb_write_state sess-1 1 3
      hb_write_backlog ''
      hb_write_plan_full none "- [x] core: swept at $hb_rn_c via .jeffy/probes/core - probed every entry point"
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALE ROWS:' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'src/a.c has changed since'; then
        pass "stop hook names a swept row stale when its file was renamed out of the battery's paths (HB-3)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a file renamed out of a battery's paths as unchanged and kept the row fresh"
      fi
      hb_proj="$hb_rn_proj"; hb_state="$hb_rn_state"

      # P1-60: the loop leaks through any channel that derives a published
      # artifact from the tree, and rust-semver's crate tarball would have
      # shipped 43 loop paths because its packaging probe graded exit status
      # instead of contents. The hook now lists the artifact's real contents
      # at the declaration and refuses when a loop path rides. Stub tools
      # make the check deterministic on hosts with or without real cargo/npm:
      # the stub answers exactly what the real tool's contract answers, and
      # what is under test is the hook's grading of that answer.
      mkdir -p "$hb_tmp/pkgbin"
      # shellcheck disable=SC2016  # the stub must receive $1 literally
      printf '#!/bin/bash\nif [ "$1" = "package" ]; then printf "Cargo.toml\\nsrc/lib.rs\\n.jeffy/metrics/x.jsonl\\nPLAN.md\\n"; exit 0; fi\nexit 1\n' > "$hb_tmp/pkgbin/cargo"
      chmod +x "$hb_tmp/pkgbin/cargo"
      printf '[package]\nname = "x"\nversion = "0.1.0"\n' > "$hb_proj/Cargo.toml"
      hb_git add Cargo.toml >/dev/null
      hb_git commit -q -m cargo-manifest
      hb_recommit_artifact
      hb_c3="$(hb_git rev-parse HEAD)"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c3 - 2026-01-01"
      hb_write_plan_full none "- [x] core: swept at $hb_c2 via .jeffy/probes/core - re-swept after the change"
      hb_out="$(PATH="$hb_tmp/pkgbin:$PATH" hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'crate tarball would carry' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'PLAN.md'; then
        pass "stop hook refuses a declaration whose crate tarball would ship loop state (P1-60)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a declaration over a crate tarball carrying the loop's state"
      fi

      # shellcheck disable=SC2016  # the stub must receive $1 literally
      printf '#!/bin/bash\nif [ "$1" = "package" ]; then printf "Cargo.toml\\nsrc/lib.rs\\n"; exit 0; fi\nexit 1\n' > "$hb_tmp/pkgbin/cargo"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c3 - 2026-01-01"
      hb_out="$(PATH="$hb_tmp/pkgbin:$PATH" hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a declaration whose crate tarball excludes the loop (P1-60 control)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a crate whose tarball is clean"
      fi

      # The npm channel, graded from npm pack's JSON contract.
      # Staging is targeted, never add -A: the sandbox keeps its state files
      # deliberately untracked, and an add -A here once swept BACKLOG.md into
      # tracking, which made every later fixture write read as a dirty
      # tracked change and broke the hygiene scenarios downstream.
      hb_git rm -q Cargo.toml >/dev/null 2>&1
      printf '#!/bin/bash\nprintf "[{\\"files\\":[{\\"path\\":\\"package.json\\"},{\\"path\\":\\"BACKLOG.md\\"}]}]\\n"\n' > "$hb_tmp/pkgbin/npm"
      chmod +x "$hb_tmp/pkgbin/npm"
      printf '{"name":"x","version":"0.1.0"}\n' > "$hb_proj/package.json"
      hb_git add package.json >/dev/null
      hb_git commit -q -m npm-manifest
      hb_recommit_artifact
      hb_c4="$(hb_git rev-parse HEAD)"
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $hb_c4 - 2026-01-01"
      hb_out="$(PATH="$hb_tmp/pkgbin:$PATH" hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'npm package would carry' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'BACKLOG.md'; then
        pass "stop hook refuses a declaration whose npm package would ship loop state (P1-60)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a declaration over an npm package carrying the loop's state"
      fi
      # The manifest is tracked, so its removal is committed - a bare rm
      # leaves the shared sandbox dirty and the hygiene scenarios that
      # re-enter it later flag this cleanup instead of their own fixture,
      # which is exactly what happened on this check's first green run.
      hb_git rm -q package.json >/dev/null 2>&1
      hb_git commit -q -m cleanup-manifests
      hb_recommit_artifact
      rm -f "$hb_tmp/pkgbin/cargo" "$hb_tmp/pkgbin/npm"
      rm -f "$hb_state"

      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    else
      skip "converged-hash git scenarios (git not on PATH)"
    fi

    # Verify-command check: the project's own gate runs at the converged
    # stop under a timeout; none skips it, a red or overrunning gate blocks
    # the promise, and a missing ledger fails open with a stderr note.
    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan 'exit 0'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts the promise when the Verify command is green"
    else
      fault "stop hook rejected a convergence promise with a green Verify command"
    fi
    # P2-34: a bare JEFFY CONVERGED without promise tags is conversation, not
    # a declaration - the prompt says the tagged form is the declaration and
    # is never written in any other context - and no fixture ever sent one,
    # so the parse that distinguishes them was pinned by nothing.
    hb_write_state sess-1 1 3
    hb_write_journal 1 3
    hb_out="$(hb_run sess-1 'the run will end with JEFFY CONVERGED once the gate passes' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Do the jeffy iteration now.' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook re-feeds an untagged JEFFY CONVERGED as an ordinary turn (P2-34)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook treated untagged promise text as a declaration or failed to re-feed"
    fi
    rm -f "$hb_state"
    # A journal entry carrying both verdicts decides nothing: the artifact is the
    # verdict. This legacy fixture has none, so its PASS line stands.
    hb_write_state sess-1 1 3
    hb_write_journal_entries '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - after invocation 1 returned Evaluator: REJECT - one.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ]; then
      pass "stop hook does not take a quoted REJECT in a closing entry for the verdict"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook took a REJECT quoted in a PASS entry for the verdict"
    fi
    hb_write_journal 1 3

    # P1-63 (form half): a Settled-class line settled as fixed with no
    # recorded command cannot be re-checked by anyone - ryu's gate lost an
    # invocation to a Settled count its own enumeration contradicted. The
    # hook refuses the form that makes re-checking impossible; the corpus
    # records enumerations in free shapes, so a backticked command or an
    # enumerated-by phrase both satisfy it (the widened predicate came from
    # replaying the strict one over 58 trees and tripping 42 that were fine).
    hb_write_state sess-1 1 3
    hb_write_plan 'exit 0'
    printf '# Backlog\n\n## Now\n\n## Next\n\n## Later\n\n## Settled classes\n\n- Unchecked casts across the parser: fixed class-complete at iteration 4.\n\n## Converged\n\n' > "$hb_proj/BACKLOG.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'records no enumeration' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Unchecked casts'; then
      pass "stop hook refuses a declaration over a fixed Settled-class line with no enumeration (P1-63)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a declaration over an unre-checkable Settled-class line"
    fi
    hb_write_state sess-1 1 3
    # shellcheck disable=SC2016  # the backticked command is fixture data
    printf '# Backlog\n\n## Now\n\n## Next\n\n## Later\n\n## Settled classes\n\n- Unchecked casts across the parser: fixed class-complete, enumerated by: `grep -rn "as any" src/` -> 0 sites.\n\n## Converged\n\n' > "$hb_proj/BACKLOG.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts a declaration whose Settled-class lines record their enumerations (P1-63 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a Settled-class line that records its enumeration"
    fi

    # P1-63 (reference half): the closing entry's carried list is the
    # structured home of the present-tense carried claim, and a run lost a
    # gate invocation to prose naming a carried finding no ledger held. The
    # hook verifies the structured direction: every open carried Low's ID
    # appears in this run's closing entry.
    hb_write_state sess-1 1 3
    hb_write_backlog '- [ ] L-9 (Low, runtime, correctness): trailing space kept. Acceptance: true.'
    hb_write_journal 1 3
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'never names it' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'L-9'; then
      pass "stop hook refuses a declaration whose closing entry omits a carried Low (P1-63)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a declaration whose closing entry names no carried Low"
    fi
    hb_write_state sess-1 1 3
    hb_write_journal_entries '## iter 1/3 | sess-1-000000 | 2026-01-01 | T1 | done:::Verification: Evaluator: PASS - clean sweep. Carried: L-9, accurately Low.'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook accepts a declaration whose closing entry names each carried Low (P1-63 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a closing entry that names its carried Low"
    fi
    hb_write_backlog ''
    hb_write_journal 1 3

    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan 'exit 3'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exited 3' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects the promise when the Verify command fails"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a convergence promise with a failing Verify command"
    fi

    hb_write_state sess-1 1 3 1
    hb_write_backlog ''
    hb_write_plan 'sleep 5'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exceeded the 1s timeout' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook rejects the promise when the Verify command exceeds verify_timeout_seconds"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled a Verify command overrunning its timeout"
    fi

    # P1-31: the bound is measured, not guessed. With no state key the hook
    # derives its timeout from PLAN.md's "Verify duration: <N>s" line at 3x
    # headroom, floored at the old 240s default; a state key still wins.
    # A verify command exiting 124 of its own accord reads as a timeout (a
    # recorded Declined quirk), which makes the ${vt} in the refusal message
    # observable in milliseconds - no fixture has to actually sleep out a
    # bound. The refusal must also name the remedy, because the operator who
    # meets it is standing at a declaration with a slow suite, not reading
    # this script.
    hb_write_plan_duration() { # $1 command, $2 Verify duration payload
      printf '# Plan\n\n## Verify command\nCommand: %s\nVerify duration: %s\n\n## Surface inventory\n- [x] core: swept at abc1234 - all entry points probed\n' "$1" "$2" > "$hb_proj/PLAN.md"
    }
    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan_duration 'exit 124' '100s measured 2026-01-01'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exceeded the 300s timeout' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Verify duration:'; then
      pass "stop hook derives its verify bound from PLAN.md's Verify duration line (100s -> 300s), and the refusal names the remedy"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook did not derive its verify bound from the recorded Verify duration"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan_duration 'exit 124' '10s measured 2026-01-01'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exceeded the 240s timeout'; then
      pass "stop hook floors a derived verify bound at the 240s default (10s -> 240s, never twitchier than before)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let a tiny recorded duration lower the verify bound below the default"
    fi

    hb_write_state sess-1 1 3 7
    hb_write_backlog ''
    hb_write_plan_duration 'exit 124' '100s measured 2026-01-01'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exceeded the 7s timeout'; then
      pass "stop hook lets an explicit verify_timeout_seconds outrank the PLAN-derived bound (7s wins over 300s)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled precedence between the state key and the PLAN-derived bound"
    fi

    # HB-8: a state key of 0 is unset, never GNU timeout's "no limit", so the
    # bound falls through to the measured chain (100s -> 300s).
    hb_write_state sess-1 1 3 0
    hb_write_backlog ''
    hb_write_plan_duration 'exit 124' '100s measured 2026-01-01'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exceeded the 300s timeout'; then
      pass "stop hook reads verify_timeout_seconds 0 as unset and falls through to the PLAN-derived bound (HB-8)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook passed verify_timeout_seconds 0 through as the bound"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan none
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook skips the verify check when the Verify command is none"
    else
      fault "stop hook ran a Verify command declared none"
    fi

    # Template-shape contract: plan-default.md writes prose under the
    # heading and the command on a "Command:" line. The hook must run
    # that line, never the prose - live-reproduced when the prose parsed
    # as the command and exited 127, rejecting a legitimate convergence.
    hb_write_plan_templated() { # $1 command for the Command: line
      printf '# Plan\n\n## Verify command\nOne runnable command that must exit 0 for this project to count as unbroken.\n\nCommand: %s\n\n## Surface inventory\n- [x] core: swept at abc1234 - all entry points probed\n' "$1" > "$hb_proj/PLAN.md"
    }
    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan_templated 'exit 0'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook parses the template-shaped Verify section (Command: line, not prose)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled a template-shaped Verify section with a green command"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan_templated 'exit 3'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exited 3' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook runs the Command: line of a template-shaped Verify section"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook did not run the Command: line of a template-shaped Verify section"
    fi

    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_write_plan_templated none
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook skips a template-shaped Verify command declared none"
    else
      fault "stop hook ran a template-shaped Verify command declared none"
    fi
    hb_write_plan none

    # A missing PLAN.md is refused: the inventory, staleness, oracle and verify
    # checks all read it. Sits before the timeout check in the hook, so this
    # scenario runs even where coreutils timeout is absent.
    hb_write_state sess-1 1 3
    hb_write_backlog ''
    rm -f "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'PLAN.md is missing'; then
      pass "stop hook refuses a declaration over a missing PLAN.md"
    else
      fault "stop hook mishandled a missing PLAN.md at promise time"
    fi
    hb_write_plan none

    # A missing BACKLOG.md is NOT the same fail-open shape as a missing
    # PLAN.md above, and 1.8.0 separates them. PLAN.md's absence costs one
    # check, the verify gate, and the hook says so. BACKLOG.md's absence cost
    # every check: the open-task test, the Converged hash, the surface
    # inventory's sibling, and both gates 1.7.0 added all read it, and the
    # hook accepted the promise before any of them ran. It was the broadest
    # fail-open left in the engine and the only shape where "the stop is
    # machine-checked" was untrue. It re-feeds rather than ending the run, so
    # a ledger lost to a bad rotation is repairable inside the budget.
    hb_write_state sess-1 1 3
    rm -f "$hb_proj/BACKLOG.md"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'BACKLOG.md is missing' \
      && [ -f "$hb_state" ] && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook refuses a promise with no BACKLOG.md in the tree (the broadest 1.7.0 fail-open)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a convergence promise with no ledger in the tree"
    fi
    hb_write_backlog ''

    # Iteration hygiene, tracked-tree check: a modified tracked file rides
    # the re-feed as evidence; untracked files never fire it - salvage and
    # the checkpoint's git add -A own those.
    if [ -d "$hb_tmp/gitproj/.git" ]; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/gitproj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      hb_write_journal 1 3
      hb_git add JOURNAL.md >/dev/null
      hb_git commit -q -m reseed-journal

      hb_write_state sess-1 1 3
      printf 'dirty\n' > "$hb_proj/product.txt"
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook flags uncommitted tracked changes on the re-feed"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a dirty tracked tree re-feed silently"
      fi
      hb_git checkout -q -- product.txt

      hb_write_state sess-1 1 3
      printf 'junk\n' > "$hb_proj/junk.txt"
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook ignores untracked files in the tracked-tree check"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook flagged untracked files as hygiene violations"
      fi
      # P1-48: oscillation and the attempt limit. The stall gate asks whether
      # anything moved; these ask whether what moved went anywhere. A run that
      # edits a source file and reverts it two iterations later moves a
      # non-memory path every single iteration, so it passes the stall gate
      # forever while achieving nothing. These run in the git fixture because
      # the content hash is a real ls-tree over a real repository - a synthetic
      # state file would prove the arithmetic and not the behaviour.
      hb_write_backlog ''
      printf 'v-osc-A\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m osc-a >/dev/null 2>&1 || true
      hb_osc_head_a="$(hb_git rev-parse HEAD)"
      hb_osc_hash_a="$(hb_git ls-tree -r HEAD | awk -F'\t' 'NF == 2 && $2 !~ /^(PLAN\.md|BACKLOG\.md|JOURNAL\.md|JOURNAL-archive\.md|\.jeffy\/.*|\.claude\/jeffy-loop\.local\.md|\.claude\/settings\.local\.json)$/ { print $1 "\t" $2 }' | cksum | tr ' \t' '--')"

      printf 'v-osc-B\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m osc-b >/dev/null 2>&1 || true

      # Back to A: the tree now holds content it already held, which is the
      # signature the plain tree hash cannot see because the journal moved too.
      printf 'v-osc-A\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m osc-back >/dev/null 2>&1 || true
      hb_osc_head_c="$(hb_git rev-parse HEAD)"
      hb_write_journal 3 10

      hb_write_state_stall sess-1 3 10 "$hb_osc_head_a" stale-0 0
      hb_state_addkey "fingerprints: 1|T1|$hb_osc_hash_a|1;2|T2|other-hash|1"
      hb_out="$(hb_run sess-1 'worked the task' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'OSCILLATION' \
        && grep -q '^oscillation: 1$' "$hb_state"; then
        pass "stop hook sees a tree returned to a state it already held and calls it oscillation, not progress"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a revert-to-a-previous-tree as ordinary progress, which is a whole budget spent looking productive"
      fi

      # Armed, and it happens again: the run ends.
      hb_write_state_stall sess-1 3 10 "$hb_osc_head_a" stale-0 0
      hb_state_addkey "fingerprints: 1|T1|$hb_osc_hash_a|1;2|T2|other-hash|1"
      hb_state_addkey 'oscillation: 1'
      hb_err="$(hb_run sess-1 'worked the task' '' 2>&1 1>/dev/null)"
      if [ ! -f "$hb_state" ] && printf '%s' "$hb_err" | grep -qF 'oscillating rather than progressing'; then
        pass "a second oscillation ends the run"
      else
        printf '%s\n' "$hb_err"
        fault "the second oscillation did not end the run"
      fi

      # A tree that genuinely moved forward is not oscillation, and the strike
      # resets - the control that keeps this from firing on every run.
      printf 'v-osc-D\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m osc-d >/dev/null 2>&1 || true
      hb_write_journal 3 10
      hb_write_state_stall sess-1 3 10 "$hb_osc_head_c" stale-0 0
      hb_state_addkey "fingerprints: 1|T1|$hb_osc_hash_a|1;2|T2|other-hash|1"
      hb_state_addkey 'oscillation: 1'
      hb_out="$(hb_run sess-1 'worked the task' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && [ -f "$hb_state" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'OSCILLATION' \
        && grep -q '^oscillation: 0$' "$hb_state"; then
        pass "a tree that moved somewhere new clears the oscillation strike"
      else
        printf '%s\n' "$hb_out"
        fault "the oscillation strike did not reset on real progress, so a healthy run would die of it"
      fi

      # P1-57 was half-applied through 1.15.1. The current iteration was
      # exempted when it was ceremony, but the trail it compared against was
      # still indexed positionally, so the first task iteration after a run of
      # sweeps was measured against a ceremony iteration's content hash -
      # unchanged by design - and took a strike for work nobody had undone.
      # Under coverage-first ordering that is the normal shape rather than a
      # corner, since a run sweeps its map for several iterations and then
      # starts on the ledger; this engine's own repository hit it at iteration
      # 5 of a 10-iteration run, four sweeps followed by one task. A second
      # occurrence ends the run, so the cost is a healthy run dying with
      # budget left. The trail here is all ceremony and the tree is back at
      # hash A, which is exactly the shape that used to fault.
      printf 'v-osc-A\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m osc-a-again >/dev/null 2>&1 || true
      hb_write_journal 5 10
      hb_write_state_stall sess-1 5 10 "$hb_osc_head_a" stale-0 0
      hb_state_addkey "fingerprints: 1|ceremony|$hb_osc_hash_a|0;2|ceremony|$hb_osc_hash_a|0;3|ceremony|$hb_osc_hash_a|0"
      hb_out="$(hb_run sess-1 'worked the task' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'OSCILLATION' \
        && grep -q '^oscillation: 0$' "$hb_state"; then
        pass "a task iteration is not oscillating against a ceremony iteration's unchanged hash"
      else
        printf '%s\n' "$hb_out"
        fault "the first task iteration after a run of ceremony iterations took a false oscillation strike; a second one ends a healthy run with budget left"
      fi

      # A5: the other half of the same gate. Equality of content hashes is
      # what a tree that came back produces AND what a tree that never moved
      # produces, and the second is a project whose whole work product is loop
      # memory - which this engine's own repository is, since PLAN.md,
      # BACKLOG.md, JOURNAL.md and .jeffy/ are all excluded from the hash. Its
      # trail read one hash across four work iterations with fp_changed 0 on
      # every one, took a strike at iteration 5 and would have ended the run
      # at the next repeat. The trail here is work entries, not ceremony, so
      # the P1-57 filter above does not reach it; what clears it is that
      # nothing moved after the matched iteration.
      printf 'v-osc-A\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m osc-a-static >/dev/null 2>&1 || true
      hb_write_journal 5 10
      hb_write_state_stall sess-1 5 10 "$hb_osc_head_a" stale-0 0
      hb_state_addkey "fingerprints: 1|T1|$hb_osc_hash_a|0;2|T2|$hb_osc_hash_a|0"
      hb_out="$(hb_run sess-1 'worked the task' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'OSCILLATION' \
        && grep -q '^oscillation: 0$' "$hb_state"; then
        pass "a tree that never moved is not oscillating against its own unchanged hash"
      else
        printf '%s\n' "$hb_out"
        fault "a run whose work product is all loop memory took a false oscillation strike; the tree never left its opening state, so it cannot have returned to it"
      fi

      # Attempt limit: the same task attempted three iterations running and
      # still open. This makes the prompt's oldest unenforced rule mechanical.
      hb_write_backlog '- [ ] T7 (Medium, runtime, correctness): resists fixing. Acceptance: test.'
      hb_write_journal_task() { # $1 iteration, $2 max, $3 task id
        printf '## iter %s/%s | sess-1-000000 | 2026-01-01 | %s | done\n\nTask: %s\n' \
          "$1" "$2" "$3" "$3" >> "$hb_proj/JOURNAL.md"
      }
      : > "$hb_proj/JOURNAL.md"
      hb_write_journal_task 3 10 T7
      printf 'v-attempt\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m attempt >/dev/null 2>&1 || true
      hb_write_state_stall sess-1 3 10 "$(hb_git rev-parse HEAD)" stale-0 0
      hb_state_addkey 'fingerprints: 1|T7|h1|2;2|T7|h2|1'
      hb_out="$(hb_run sess-1 'worked the task' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ATTEMPT LIMIT' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'T7'; then
        pass "stop hook enforces the three-attempt rule the prompt has always stated and nothing checked"
      else
        printf '%s\n' "$hb_out"
        fault "a task attempted three iterations running and still open drew no attempt-limit note"
      fi

      # And it does not fire on a task that closed: the ledger is the oracle.
      hb_write_backlog ''
      hb_write_state_stall sess-1 3 10 "$(hb_git rev-parse HEAD)" stale-0 0
      hb_state_addkey 'fingerprints: 1|T7|h1|2;2|T7|h2|1'
      hb_out="$(hb_run sess-1 'worked the task' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ATTEMPT LIMIT'; then
        pass "the attempt limit stays silent once the task it counted has closed"
      else
        printf '%s\n' "$hb_out"
        fault "the attempt limit fired on a task that is no longer open"
      fi

      # One exclusion list, two callers, asserted rather than assumed: if the
      # oscillation hash and the stall gate ever disagree about what loop
      # memory is, both gates look right and the pair is wrong.
      if [ "$(grep -c 'JEFFY_LOOP_MEMORY_RE' "$hb_hook")" -ge 4 ] \
        && [ "$(grep -c "grep -vE '\^(PLAN" "$hb_hook")" -eq 0 ]; then
        pass "loop memory is enumerated once in the hook and shared by every gate that asks what moved"
      else
        fault "the hook carries more than one definition of loop memory; the stall gate and the oscillation hash will drift apart"
      fi

      rm -f "$hb_proj/junk.txt" "$hb_state"
      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    fi

    # Stall gate: progress on either recorded signal (a product path moved,
    # ledger cksum changed) stays silent and refreshes the baseline; a flat
    # iteration rides a STALL note and arms the flag. Baseline initialization
    # is asserted in the first mid-budget check above (state with no stall
    # fields, no note).
    if [ -d "$hb_tmp/gitproj/.git" ]; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/gitproj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      hb_write_backlog ''
      hb_write_journal 1 3
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m stall-baseline >/dev/null 2>&1 || true
      hb_prev_head="$(hb_git rev-parse HEAD)"
      # The recorded baseline has to be a commit this repository holds, and
      # the commit after it has to carry a product path: from 1.7.0 a HEAD
      # that moved for loop bookkeeping alone is not progress, so a fixture
      # that only moves HEAD proves nothing about the progress branch.
      printf 'v-stall\n' > "$hb_proj/product.txt"
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m stall-product >/dev/null 2>&1 || true
      hb_head="$(hb_git rev-parse HEAD)"
      hb_ck="$(hb_backlog_sig)"

      hb_write_state_stall sess-1 1 3 "$hb_prev_head" "$hb_ck" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q "^last_head: $hb_head\$" "$hb_state" \
        && grep -q '^stall: 0$' "$hb_state" \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook stays silent when a product path moved since the last re-feed (baseline refreshed)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook mishandled a committing iteration in the stall gate"
      fi

      hb_write_state_stall sess-1 1 3 "$hb_head" stale-0 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q "^last_backlog: $hb_ck\$" "$hb_state" \
        && grep -q '^stall: 0$' "$hb_state"; then
        pass "stop hook counts a backlog-only change as progress (no commit needed)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook flagged a backlog-only iteration as flat"
      fi

      # P1-19: the two definitions of ledger progress agreed on task lines
      # and disagreed on everything else in the file. The hook checksummed
      # the whole of BACKLOG.md, so a reworded Declined note or a new Settled
      # classes line read as progress here while the prompt's own stall rule
      # - no BACKLOG.md item changed state - called the same iteration a
      # stall. The laxer definition was the one deciding whether a run kept
      # going. Now both are the task lines under Now, Next and Later.
      hb_write_backlog ''
      hb_ck_prose="$(hb_backlog_sig)"
      printf '\n## Declined\n\nD1: reworded on the way past, no task line touched.\n' >> "$hb_proj/BACKLOG.md"
      if [ "$(hb_backlog_sig)" = "$hb_ck_prose" ] \
        && [ "$(cksum < "$hb_proj/BACKLOG.md" | tr ' \t' '--')" != "$(printf '' | cksum | tr ' \t' '--')" ]; then
        hb_write_state_stall sess-1 1 3 "$hb_head" "$hb_ck_prose" 0
        hb_out="$(hb_run sess-1 'still working' '')"
        if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
          && grep -q '^stall: 1$' "$hb_state"; then
          pass "stop hook reads a BACKLOG.md prose edit that moved no task line as a stall, not progress"
        else
          printf '%s\n' "$hb_out"
          fault "stop hook counted a ledger prose edit as progress while the prompt called it a stall"
        fi
      else
        fault "the ledger-signal fixture did not build a prose-only BACKLOG.md change"
      fi

      # And the other side of the same definition: a task line that moved
      # between sections is a state change even though the file's task lines
      # are otherwise identical.
      hb_write_backlog '- [ ] T9 (Low, docs, documentation): a filed task. Acceptance: the check runs.'
      hb_ck_moved="$(hb_backlog_sig)"
      hb_write_backlog ''
      printf '\n## Declined\n\n- [ ] T9 (Low, docs, documentation): a filed task. Acceptance: the check runs.\n' >> "$hb_proj/BACKLOG.md"
      hb_write_state_stall sess-1 1 3 "$hb_head" "$hb_ck_moved" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 0$' "$hb_state"; then
        pass "stop hook counts a task line moved out of Now to Declined as a ledger state change"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook missed a task line leaving the open sections"
      fi
      hb_write_backlog ''
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m stall-ledger-reset >/dev/null 2>&1 || true
      hb_head="$(hb_git rev-parse HEAD)"
      hb_ck="$(hb_backlog_sig)"

      hb_write_state_stall sess-1 1 3 "$hb_head" "$hb_ck" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no progress' \
        && grep -q '^stall: 1$' "$hb_state" \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook flags the first flat iteration with a STALL note and arms the flag"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook missed a flat iteration"
      fi

      # Second strike: a flat iteration with the flag already armed ends
      # the run the way budget exhaustion does.
      hb_write_state_stall sess-1 2 6 "$hb_head" "$hb_ck" 1
      hb_fl_before="$(fl_n "$hb_proj")"
      hb_fh_before="$(fl_has "$hb_proj" "end${fl_tab}stall-two-flat")"
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
        pass "stop hook ends the run on the second consecutive flat iteration (state deleted, stderr note)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook did not end a stalled run on the second flat iteration"
      fi
      if [ "$(fl_n "$hb_proj")" = "$((hb_fl_before + 1))" ] \
        && [ "$(fl_has "$hb_proj" "end${fl_tab}stall-two-flat")" = "$((hb_fh_before + 1))" ] \
        && grep -qF '(rule stall-two-flat)' "$hb_tmp/hb_err.txt"; then
        pass "a run ended by the stall gate appends a fire line on the end path"
      else
        cat "$hb_proj"/.jeffy/metrics/*.fires.tsv 2>/dev/null
        cat "$hb_tmp/hb_err.txt"
        fault "a run ended by the stall gate left no fire line on the end path, or its note names no rule"
      fi

      # Progress with the flag armed clears it; a later flat iteration is
      # strike 1 again, not strike 2 - proven on the hook's own state
      # rewrites across two consecutive invocations.
      hb_write_state_stall sess-1 1 3 "$hb_prev_head" "$hb_ck" 1
      hb_out="$(hb_run sess-1 'still working' '')"
      hb_out2=""
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 0$' "$hb_state"; then
        hb_out2="$(hb_run sess-1 'still working' '')"
      fi
      if [ -n "$hb_out2" ] \
        && [ "$(printf '%s' "$hb_out2" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out2" | jq -r '.reason' | grep -qF 'STALL:' \
        && [ -f "$hb_state" ] \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook clears the stall flag on progress (later flat iteration is strike 1, not strike 2)"
      else
        printf '%s\n%s\n' "$hb_out" "$hb_out2"
        fault "stop hook mishandled the stall flag across progress and a later flat iteration"
      fi

      # Archive integrity: JOURNAL-archive.md is append-only across every
      # rotation and every run, so its entry count can never fall. A rotation
      # that writes the archive instead of appending to it destroys the run's
      # own record, and nothing else notices, because the live journal looks
      # healthy afterwards. Observed on bukosabino/ta: the second rotation of
      # a 64-iteration run destroyed all 18 entries the first had preserved.
      hb_write_state_archive() { # $1 session_id, $2 iteration, $3 max, $4 last_archive
        {
          printf -- '---\n'
          printf 'session_id: %s\n' "$1"
          printf 'iteration: %s\n' "$2"
          printf 'max_iterations: %s\n' "$3"
          printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
          printf 'focus: speed\n'
          printf 'completion_promise: JEFFY CONVERGED\n'
          printf 'last_archive: %s\n' "$4"
          printf 'started_at: 2026-01-01T00:00:00Z\n'
          printf -- '---\n'
          printf 'Jeffy loop state.\n'
        } > "$hb_state"
      }
      hb_write_archive() { # $1 entry count
        printf '# Journal archive\n\n' > "$hb_proj/JOURNAL-archive.md"
        hb_i=1
        while [ "$hb_i" -le "$1" ]; do
          printf '## iter %s/9 | sess-1 | 2026-01-01 | T%s | done\n\nTask: t.\n\n' \
            "$hb_i" "$hb_i" >> "$hb_proj/JOURNAL-archive.md"
          hb_i=$((hb_i + 1))
        done
      }

      hb_write_journal 1 3
      hb_write_archive 3
      hb_write_state_archive sess-1 1 3 12
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m archive-shrank >/dev/null 2>&1 || true
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md fell from 12 entries to 3' \
        && grep -q '^last_archive: 3$' "$hb_state"; then
        pass "stop hook catches a rotation that overwrote JOURNAL-archive.md instead of appending"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook missed a shrinking JOURNAL-archive.md (silent journal loss)"
      fi

      hb_write_journal 1 3
      hb_write_archive 7
      hb_write_state_archive sess-1 1 3 3
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m archive-grew >/dev/null 2>&1 || true
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md' \
        && grep -q '^last_archive: 7$' "$hb_state"; then
        pass "stop hook stays silent when a rotation appends to the archive (baseline advances)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook flagged a legitimate appending rotation"
      fi

      hb_write_journal 1 3
      rm -f "$hb_proj/JOURNAL-archive.md"
      hb_write_state_archive sess-1 1 3 4
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m archive-deleted >/dev/null 2>&1 || true
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md held 4 entries at the previous turn end and is now missing'; then
        pass "stop hook catches a deleted JOURNAL-archive.md"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook missed a deleted JOURNAL-archive.md"
      fi

      # A project that has never rotated must not trip the check, and the
      # first re-feed of an upgraded run has no recorded baseline at all.
      hb_write_journal 1 3
      rm -f "$hb_proj/JOURNAL-archive.md"
      hb_write_state sess-1 1 3
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m archive-absent >/dev/null 2>&1 || true
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md' \
        && grep -q '^last_archive: none$' "$hb_state"; then
        pass "stop hook ignores a project that has never rotated (no archive, no baseline)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook mishandled a project with no JOURNAL-archive.md"
      fi

      rm -f "$hb_state"
      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    fi

    # Stall gate degrades: a non-git project stalls out on the ledger
    # signal alone; a project with neither signal skips the gate with a
    # stderr note; the budget path ends the run normally even with the
    # flag armed and both signals flat (the budget is the hard stop).
    hb_write_backlog ''
    hb_ck0="$(hb_backlog_sig)"
    hb_write_state_stall sess-1 2 6 none "$hb_ck0" 1
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
      pass "stop hook stalls out a non-git project on the backlog signal alone"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled the stall gate in a non-git project"
    fi

    rm -f "$hb_proj/BACKLOG.md"
    hb_write_state_stall sess-1 2 6 none none 1
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
      && grep -q 'skipping the stall check' "$hb_tmp/hb_err.txt"; then
      pass "stop hook skips the stall gate with a stderr note when neither signal exists"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled a project with no stall signals"
    fi
    hb_write_backlog ''

    # No map here: a clean ledger over a swept map at the last iteration is
    # what the closing extension is granted on, and this turn has to end.
    printf '# Plan\n\n## Verify command\nCommand: none\n' > "$hb_proj/PLAN.md"
    hb_write_state_stall sess-1 6 6 none "$hb_ck0" 1
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && ! grep -q 'stalled' "$hb_tmp/hb_err.txt"; then
      pass "stop hook budget exhaustion wins over the stall gate (normal run end, no stall note)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let the stall gate interfere with budget exhaustion"
    fi
    hb_write_plan none

    hb_write_state_stall sess-1 2 6 none "$hb_ck0" 1
    hb_write_plan none
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && ! grep -q 'stalled' "$hb_tmp/hb_err.txt"; then
      pass "stop hook accepts a valid promise with the stall flag armed (promise path never evaluates the gate)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let the stall gate interfere with the promise-accept path"
    fi

    # --- P1-1: the stall gate against the engine's own commit behaviour ----
    # Every scenario above drove the gate with synthetic state. The engine
    # does not behave that way: the iteration prompt mandates a checkpoint
    # commit and a bookkeeping commit every iteration, so HEAD moves at every
    # turn end of every git project - which is every project in the corpus -
    # and both strikes were unreachable in all of them. These cases drive
    # real iterations with real commits, and the progress signal they hold
    # the hook to is a path outside the loop's own state files.
    if command -v git >/dev/null 2>&1; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/p11proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude" "$hb_proj/.jeffy/probes/core"
      hb_git init -q -b main
      hb_write_plan none
      hb_write_backlog ''
      printf 'v1\n' > "$hb_proj/product.txt"
      printf '#!/bin/sh\nexit 0\n' > "$hb_proj/.jeffy/probes/core/run.sh"
      # Bootstrap gitignores the loop state file, because the checkpoint's
      # git add -A would otherwise commit transient session state every
      # iteration - and a state file inside the tree is a path outside the
      # exclusion list, so it would read as product progress at every single
      # turn and hand the gate back exactly the tautology it just lost.
      printf '.claude/jeffy-loop.local.md\n' > "$hb_proj/.gitignore"
      hb_write_journal_entries
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m p11-base >/dev/null 2>&1
      hb_p11_ck="$(hb_backlog_sig)"
      # One real iteration: write the journal entry this iteration is
      # supposed to have written, commit it the way the checkpoint does, and
      # hand the hook the head it recorded at the previous turn end.
      hb_p11_iter() { # $1 iteration, $2 heading suffix (type | status), $3 what else the iteration touched
        hb_p11_prev="$(hb_git rev-parse HEAD)"
        case "${3:-}" in
          product) printf 'v-%s\n' "$1" > "$hb_proj/product.txt" ;;
          battery) printf '#!/bin/sh\n# refreshed at %s\nexit 0\n' "$1" > "$hb_proj/.jeffy/probes/core/run.sh" ;;
        esac
        hb_write_journal_entries "## iter $1/9 | sess-1-000000 | 2026-01-01 | $2"
        hb_git add -A >/dev/null 2>&1
        hb_git commit -q -m "jeffy: iter $1/9" >/dev/null 2>&1
      }

      # (1) Two journal-only task iterations. Each one commits, so the old
      # gate read both as progress and neither strike could ever land.
      hb_p11_iter 1 'T1 | done'
      hb_write_state_stall sess-1 1 9 "$hb_p11_prev" "$hb_p11_ck" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no progress' \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook flags a journal-only iteration that committed (the engine's own commits are not progress)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read the mandated checkpoint commit as progress - the first strike is dead in git projects"
      fi

      hb_p11_iter 2 'T2 | done'
      hb_write_state_stall sess-1 2 9 "$hb_p11_prev" "$hb_p11_ck" 1
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
        pass "stop hook ends the run on a second committing journal-only iteration (the second strike lands in a git project)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook could not end a stalled run in a git repository"
      fi

      # (2) The shape the naive fix would kill: a closeout audit that files
      # nothing, then the evaluator gate. Both legitimately change state
      # files only, and two in a row are the correct convergence sequence.
      # The flag is armed going in, so without the exemption the audit ends
      # the run on the spot; it must survive, and the flag must survive with
      # it - an exempt iteration is transparent to the gate, neither strike
      # nor absolution.
      hb_p11_iter 3 'AUDIT | audit'
      hb_write_state_stall sess-1 3 9 "$hb_p11_prev" "$hb_p11_ck" 1
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && ! grep -q 'stalled' "$hb_tmp/hb_err.txt" \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook exempts a closeout AUDIT iteration from the strike and preserves the flag"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook struck a closeout audit that changed only state files"
      fi

      hb_p11_iter 4 'EVALUATOR | audit'
      hb_write_state_stall sess-1 4 9 "$hb_p11_prev" "$hb_p11_ck" 1
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && ! grep -q 'stalled' "$hb_tmp/hb_err.txt" \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook exempts an EVALUATOR iteration from the strike (the convergence sequence is not a stall)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook ended a converging run on its own evaluator gate"
      fi

      # (3) A one-line source change alongside the state files is progress,
      # and it clears the armed flag.
      hb_p11_iter 5 'T5 | done' product
      hb_write_state_stall sess-1 5 9 "$hb_p11_prev" "$hb_p11_ck" 1
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 0$' "$hb_state"; then
        pass "stop hook counts a source change committed with the state files as progress"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook missed a real product change in the stall gate"
      fi

      # (4) A battery-only iteration draws the note: .jeffy/ is loop memory
      # in the converged-tree test, so it is loop memory here too, and the
      # iteration prompt's own stall rule carries the same list.
      hb_p11_iter 6 'T6 | done' battery
      hb_write_state_stall sess-1 6 9 "$hb_p11_prev" "$hb_p11_ck" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook flags a battery-only iteration (.jeffy/ is loop memory on both lists)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a .jeffy/ write as product progress"
      fi

      # The bound on the diff: a recorded head this repository cannot resolve
      # - a state file carried from another checkout, a rewritten history -
      # is an infrastructure gap, not evidence of a stall, and fails open.
      hb_write_state_stall sess-1 6 9 deadbeefdeadbeefdeadbeefdeadbeefdeadbeef "$hb_p11_ck" 1
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && ! grep -q 'stalled' "$hb_tmp/hb_err.txt" \
        && grep -q '^stall: 0$' "$hb_state"; then
        pass "stop hook fails open when the recorded head is not a commit in this repository"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook struck a run over a baseline it could not resolve"
      fi

      # All four ceremony types, each exempt with the count fresh, and each
      # leaving the armed flag exactly as it found it. AUDIT and EVALUATOR
      # are proven above; RATCHET re-declares an unchanged tree and WRAPUP
      # tidies the ledger and writes a handoff, and both are journal-only by
      # design, so a rejected declaration that reaches this gate must not
      # strike either.
      hb_write_state_ceremony() { # $1 iteration, $2 last_head, $3 stall, $4 ceremony count
        {
          printf -- '---\n'
          printf 'session_id: sess-1\niteration: %s\nmax_iterations: 12\n' "$1"
          printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
          printf 'focus: speed\ncompletion_promise: JEFFY CONVERGED\n'
          printf 'last_head: %s\nlast_backlog: %s\nstall: %s\nstall_ceremony: %s\n' "$2" "$hb_p11_ck" "$3" "$4"
          printf 'started_at: 2026-01-01T00:00:00Z\n'
          printf -- '---\nJeffy loop state.\n'
        } > "$hb_state"
      }
      hb_p11_types_ok=1
      for hb_p11_t in AUDIT EVALUATOR RATCHET WRAPUP; do
        hb_p11_iter 7 "$hb_p11_t | audit"
        hb_write_state_ceremony 7 "$hb_p11_prev" 1 0
        hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
        if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
          && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
          && grep -q '^stall: 1$' "$hb_state" \
          && grep -q '^stall_ceremony: 1$' "$hb_state"; then
          :
        else
          printf 'type %s: %s\n' "$hb_p11_t" "$hb_out"
          hb_p11_types_ok=0
        fi
      done
      if [ "$hb_p11_types_ok" = "1" ]; then
        pass "stop hook exempts every ceremony type (AUDIT, EVALUATOR, RATCHET, WRAPUP) and counts each one"
      else
        fault "stop hook struck a ceremony iteration that legitimately touches state files only"
      fi

      # And the exemption is bounded, because the type is eleven characters
      # the graded party types into its own journal. Three consecutive
      # ceremony iterations are the whole convergence sequence the prompt
      # describes; at the cap the ordinary strike logic resumes.
      hb_p11_iter 7 'AUDIT | audit'
      hb_write_state_ceremony 7 "$hb_p11_prev" 0 3
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook draws the note on a fourth consecutive ceremony iteration (the exemption is capped)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a run type AUDIT indefinitely to hold the stall gate off"
      fi

      hb_p11_iter 7 'AUDIT | audit'
      hb_write_state_ceremony 7 "$hb_p11_prev" 1 3
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
        pass "stop hook ends a run that kept typing a ceremony type past the cap"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook could not end a run hiding behind the ceremony exemption"
      fi

      # P1-29: an iteration whose entry honestly records blocked did real
      # work and refused an unearned checkpoint - the canonical case is a
      # verify still in flight at turn end, which is how a run died three
      # minutes before its own verify returned green. The status word joins
      # the ceremony exemption under the same cap, so the strike logic is
      # unchanged for every run that never writes it and bounded for one
      # that always does.
      hb_p11_iter 7 'T7 | blocked'
      hb_write_state_ceremony 7 "$hb_p11_prev" 1 0
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 1$' "$hb_state" \
        && grep -q '^stall_ceremony: 1$' "$hb_state"; then
        pass "stop hook exempts an iteration honestly recorded blocked from the stall strike (counted against the ceremony cap)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook struck an iteration that recorded blocked instead of claiming an unearned checkpoint"
      fi

      hb_p11_iter 7 'T7 | blocked'
      hb_write_state_ceremony 7 "$hb_p11_prev" 1 3
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
        pass "stop hook ends a run that types blocked past the ceremony cap (the exemption cannot become immortality)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook let a run hide behind the blocked status indefinitely"
      fi

      # A user interrupt can leave two primary entries at one index, which
      # the hygiene check above already warns about. The journal is
      # append-only, so the current entry is the later one: a stale AUDIT
      # heading in front of the real task entry must not exempt it.
      hb_p11_prev="$(hb_git rev-parse HEAD)"
      hb_write_journal_entries \
        '## iter 6/9 | sess-1-000000 | 2026-01-01 | AUDIT | audit' \
        '## iter 6/9 | sess-1-000000 | 2026-01-01 | T6 | done'
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: iter 6/9' >/dev/null 2>&1
      hb_write_state_stall sess-1 6 9 "$hb_p11_prev" "$hb_p11_ck" 1
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
        pass "stop hook reads the last primary entry at a desynced index, not a stale AUDIT heading in front of it"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a superseded AUDIT heading exempt the entry that replaced it"
      fi

      # Without started_at the run id is the bare session prefix every run of
      # the session shares, so an earlier run's audit at this index would
      # exempt this run's flat task iteration. The duplicate-index check is
      # disabled on exactly that state file; so is this.
      hb_p11_prev="$(hb_git rev-parse HEAD)"
      hb_write_journal_entries '## iter 7/9 | sess-1 | 2026-01-01 | AUDIT | audit'
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: iter 7/9' >/dev/null 2>&1
      {
        printf -- '---\n'
        printf 'session_id: sess-1\niteration: 7\nmax_iterations: 9\n'
        printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
        printf 'focus: speed\ncompletion_promise: JEFFY CONVERGED\n'
        printf 'last_head: %s\nlast_backlog: %s\nstall: 1\n' "$hb_p11_prev" "$hb_p11_ck"
        printf -- '---\nJeffy loop state.\n'
      } > "$hb_state"
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
        pass "stop hook withholds the ceremony exemption from a state file carrying no run token"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let an earlier run's audit exempt this run through a shared session prefix"
      fi

      # The harness writes .claude/settings.local.json whenever the run's own
      # work draws a permission grant, and the checkpoint's git add -A commits
      # it wherever the project does not ignore it. That is the loop's own
      # tooling moving, not the project, and reading it as progress hands the
      # gate back the tautology it just lost.
      hb_p11_prev="$(hb_git rev-parse HEAD)"
      mkdir -p "$hb_proj/.claude"
      printf '{ "permissions": { "allow": ["Bash(ls:*)"] } }\n' > "$hb_proj/.claude/settings.local.json"
      hb_write_journal_entries '## iter 8/9 | sess-1-000000 | 2026-01-01 | T8 | done'
      # Forced: a maintainer whose global git ignore file carries
      # **/.claude/settings.local.json never commits the file, and the
      # scenario then passes against a hook with no exclusion at all. That is
      # a check the defect also satisfies, so the fixture stages it by hand
      # and the case means the same thing on every machine.
      hb_git add -f .claude/settings.local.json >/dev/null 2>&1
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: iter 8/9' >/dev/null 2>&1
      hb_write_state_stall sess-1 8 9 "$hb_p11_prev" "$hb_p11_ck" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook reads a committed .claude/settings.local.json as harness churn, not product progress"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let the harness's own permission file count as an iteration's progress"
      fi

      # And the loop state file itself, wherever the bootstrap gitignore step
      # did not run: the hook rewrites it at every turn end, so a tracked copy
      # differs at every checkpoint and the gate would never fire again.
      hb_p11_prev="$(hb_git rev-parse HEAD)"
      hb_write_journal_entries '## iter 9/12 | sess-1-000000 | 2026-01-01 | T9 | done'
      hb_write_state_stall sess-1 9 12 "$hb_p11_prev" "$hb_p11_ck" 0
      hb_git add -A -f .claude >/dev/null 2>&1
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: iter 9/12' >/dev/null 2>&1
      hb_write_state_stall sess-1 9 12 "$hb_p11_prev" "$hb_p11_ck" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook reads a tracked .claude/jeffy-loop.local.md as loop state, not product progress"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let its own state file, committed where bootstrap did not ignore it, defeat the gate"
      fi

      # A run whose git HEAD disappears mid-run - a repository re-inited
      # underneath it - has no head signal at all and falls back to the
      # ledger, exactly as a project that never had git does. Deliberate:
      # the alternative reads a repository that vanished as an iteration's
      # work. Pinned because it was an unannounced change otherwise.
      hb_p11_prev="$(hb_git rev-parse HEAD)"
      mv "$hb_proj/.git" "$hb_tmp/p11-git-aside"
      hb_write_state_stall sess-1 9 12 "$hb_p11_prev" "$hb_p11_ck" 1
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt"; then
        pass "stop hook falls back to the ledger signal when the git HEAD it recorded is gone"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook mishandled a repository that disappeared mid-run"
      fi
      mv "$hb_tmp/p11-git-aside" "$hb_proj/.git"

      # A closing extension decided this turn is written by the state rewrite
      # the stall stop never reaches, so the grant evaporates. Ending the run
      # there is right - two flat task iterations are a stall whatever the
      # budget says - but the operator has to be told the +2 went with it.
      hb_p11_prev="$(hb_git rev-parse HEAD)"
      hb_write_journal_entries '## iter 9/9 | sess-1-000000 | 2026-01-01 | T9 | done'
      hb_write_plan_full none '- [x] core: swept at abc1234 - probed'
      hb_git add -A >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: iter 9/9' >/dev/null 2>&1
      hb_p11_ck2="$(hb_backlog_sig)"
      hb_write_state_stall sess-1 9 9 "$hb_p11_prev" "$hb_p11_ck2" 1
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'ending the run as stalled' "$hb_tmp/hb_err.txt" \
        && grep -q 'closing extension decided this turn is forfeited' "$hb_tmp/hb_err.txt"; then
        pass "stop hook names the closing extension it forfeits when the second strike ends the run"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook discarded a granted closing extension silently"
      fi

      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    else
      skip "stall-gate commit scenarios (git not on PATH)"
    fi

    # --- P1-1b: both tree gates in a project below the repository root ----
    # git reports paths from the repository root, and every filename in the
    # two exclusion lists is anchored at the project root. In a project that
    # is a subdirectory of a larger repository - a shape the launch pre-flight
    # states plainly and permits - nothing matched: the stall gate read every
    # iteration as progress, exactly the defect it had just been fixed for,
    # and the converged-tree test rejected every declaration by naming a state
    # file as a product path. --relative on both diffs is the whole fix.
    if command -v git >/dev/null 2>&1; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_sub_root="$hb_tmp/subrepo"
      hb_proj="$hb_sub_root/pkg"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude"
      git -C "$hb_sub_root" init -q -b main
      hb_subgit() { git -C "$hb_sub_root" -c user.email=jeffy@test -c user.name=jeffy -c core.autocrlf=false "$@"; }
      printf 'outer\n' > "$hb_sub_root/outer.txt"
      printf 'v1\n' > "$hb_proj/product.txt"
      printf '.claude/jeffy-loop.local.md\n' > "$hb_sub_root/.gitignore"
      hb_write_plan_full none '- [x] core: swept at abc1234 - probed'
      hb_write_backlog ''
      hb_write_evaluator_artifact
      hb_write_journal_entries
      hb_subgit add -A >/dev/null 2>&1
      hb_subgit commit -q -m sub-base >/dev/null 2>&1
      hb_sub_ck="$(hb_backlog_sig)"

      hb_sub_prev="$(hb_subgit rev-parse HEAD)"
      hb_write_journal_entries '## iter 1/9 | sess-1-000000 | 2026-01-01 | T1 | done'
      hb_subgit add -A >/dev/null 2>&1
      hb_subgit commit -q -m 'jeffy: iter 1/9' >/dev/null 2>&1
      hb_write_state_stall sess-1 1 9 "$hb_sub_prev" "$hb_sub_ck" 0
      hb_out="$(hb_run sess-1 'still working' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
        && grep -q '^stall: 1$' "$hb_state"; then
        pass "stop hook flags a journal-only iteration in a project below the repository root"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read repository-root-relative paths against project-root filenames (the gate is dead in a subdirectory project)"
      fi

      # The same fix on the converged-tree test: state files committed after
      # the Converged hash must not read as product paths here either.
      hb_sub_conv="$(hb_subgit rev-parse HEAD)"
      hb_write_journal_entries         '## iter 1/9 | sess-1-000000 | 2026-01-01 | AUDIT | audit'         '## iter 2/9 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok'
      hb_write_backlog '' "Converged: $hb_sub_conv - 2026-01-01"
      hb_write_evaluator_artifact
      hb_subgit add -A >/dev/null 2>&1
      hb_subgit commit -q -m 'jeffy: iter 2/9' >/dev/null 2>&1
      hb_write_state sess-1 2 9
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a declaration in a project below the repository root (state files are still state files)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook named a loop state file as a changed product path in a subdirectory project"
      fi

      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    else
      skip "subdirectory-project scenarios (git not on PATH)"
    fi

    hb_write_state sess-other 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && grep -q '^iteration: 1$' "$hb_state"; then
      pass "stop hook leaves a foreign session's state file untouched"
    else
      fault "stop hook touched a foreign session's state file"
    fi

    # A hook installed without lib/quiet-verify.sh ends the run where both the
    # user and the model can see why: the reason rides a block and the state
    # file goes, so the next stop is the silent no-op rather than the same
    # silent exit on every turn (R9). Another session's state file is never
    # touched on the way.
    mkdir -p "$hb_tmp/nolib"
    cp "$hb_hook" "$hb_tmp/nolib/stop-hook.sh"
    jq -n '{session_id: "sess-1", last_assistant_message: "still working", transcript_path: "", hook_event_name: "Stop"}' > "$hb_tmp/stdin.json"
    hb_write_state sess-1 1 3
    hb_out="$(CLAUDE_PROJECT_DIR="$hb_proj" bash "$hb_tmp/nolib/stop-hook.sh" < "$hb_tmp/stdin.json" 2>/dev/null)"
    hb_nolib_own=0
    [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'lib/quiet-verify.sh is missing' \
      && [ ! -f "$hb_state" ] && hb_nolib_own=1
    hb_write_state sess-other 1 3
    hb_out2="$(CLAUDE_PROJECT_DIR="$hb_proj" bash "$hb_tmp/nolib/stop-hook.sh" < "$hb_tmp/stdin.json" 2>/dev/null)"
    if [ "$hb_nolib_own" = 1 ] && [ -z "$hb_out2" ] && grep -q '^iteration: 1$' "$hb_state"; then
      pass "stop hook with no lib ends the run with the reason in a block and no orphan, and leaves another session's state file alone"
    else
      printf '%s\n%s\n' "$hb_out" "$hb_out2"
      fault "stop hook with no lib ended the run in silence, left its state file behind, or touched another session's"
    fi

    # A state file saved with CRLF line endings - a hand edit in a Windows
    # editor - is still this session's. The frontmatter reader kept the CR, so
    # "sess-1\r" was not sess-1: the owning session's run was classed as
    # another session's and ended after one turn with nothing on stderr. Read
    # without the CR the file has to re-feed like any other and keep counting,
    # because a rewriter that cannot see "---\r" close the frontmatter never
    # advances the counter; and --lint has to read the same session.
    hb_write_state sess-1 1 9
    awk '{ printf "%s\r\n", $0 }' "$hb_state" > "$hb_state.crlf" && mv "$hb_state.crlf" "$hb_state"
    hb_crlf_lint="$(bash "$hb_hook" --lint "$hb_proj" 2>&1 < /dev/null)"
    hb_out="$(hb_run sess-1 'still working' '')"
    hb_out2="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ "$(printf '%s' "$hb_out2" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ "$(tr -d '\r' < "$hb_state" | grep -c '^iteration: 3$')" = "1" ] \
      && printf '%s' "$hb_crlf_lint" | grep -q '^jeffy lint: '; then
      pass "stop hook reads a CRLF state file as this session's, re-feeds it and keeps counting (and --lint reads it)"
    else
      printf '%s\n%s\n%s\n' "$hb_out" "$hb_out2" "$hb_crlf_lint"
      fault "stop hook read this session's CRLF state file as a foreign session's and ended the run in silence"
    fi
    # ...and a CRLF state file that names another session is still left alone.
    hb_write_state sess-other 1 9
    awk '{ printf "%s\r\n", $0 }' "$hb_state" > "$hb_state.crlf" && mv "$hb_state.crlf" "$hb_state"
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ "$(tr -d '\r' < "$hb_state" | grep -c '^iteration: 1$')" = "1" ]; then
      pass "stop hook leaves a foreign session's CRLF state file untouched"
    else
      fault "stop hook touched a foreign session's CRLF state file"
    fi

    rm -f "$hb_state"
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ]; then
      pass "stop hook is a silent no-op without a state file"
    else
      fault "stop hook produced output with no state file present"
    fi

    # Defensive exits fail open, never trap the session. A malformed counter
    # must allow the stop and leave the state file untouched for /jeffy
    # pre-flight to adjudicate; a missing prompt file must end the loop
    # (delete the state) rather than re-feed garbage.
    hb_write_state sess-1 banana 3
    hb_out="$(hb_run sess-1 'still working' '' 2>/dev/null)"
    if [ -z "$hb_out" ] && grep -q '^iteration: banana$' "$hb_state"; then
      pass "stop hook fails open on a malformed counter (stop allowed, state intact)"
    else
      fault "stop hook mishandled a malformed iteration counter"
    fi
    # P2-30: a state file missing its iteration line used to pass the guard,
    # because the guard validated the concatenation of the two fields and
    # "" + "3" read as a well-formed 3; the rewriter then never found a line
    # to advance and the run re-fed forever. Missing is malformed.
    {
      printf -- '---\nsession_id: sess-1\nmax_iterations: 3\nprompt_path: %s\nfocus: speed\ncompletion_promise: JEFFY CONVERGED\nstarted_at: 2026-01-01T00:00:00Z\n---\nJeffy loop state.\n' "$hb_tmp/prompt.txt"
    } > "$hb_state"
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ -f "$hb_state" ] && grep -q 'malformed state file' "$hb_tmp/hb_err.txt"; then
      pass "stop hook refuses a state file with no iteration line as malformed instead of re-feeding it forever (P2-30)"
    else
      printf '%s\n' "$hb_out"; cat "$hb_tmp/hb_err.txt"
      fault "stop hook re-fed a state file that carries no iteration line"
    fi

    # HB-4: the rewriter advances the counter only inside a frontmatter opened
    # by a line reading exactly ---, while fm() reads a key anywhere, so an
    # opener with a trailing space or a UTF-8 BOM re-fed forever at one count
    # with no budget, stall or oscillation baseline ever stamped. A counter the
    # rewrite could not move is refused the way a malformed one is.
    hb_hb4_ok=1
    for hb_hb4 in space bom; do
      hb_write_state sess-1 1 3
      if [ "$hb_hb4" = bom ]; then
        { printf '\357\273\277'; cat "$hb_state"; } > "$hb_state.b" && mv "$hb_state.b" "$hb_state"
      else
        awk 'NR == 1 { $0 = $0 " " } { print }' "$hb_state" > "$hb_state.b" && mv "$hb_state.b" "$hb_state"
      fi
      rm -f "$hb_state.refused"
      # 1.25.0 (review F9): the first stop after the failed advance is blocked
      # once, with the opener rule as the reason, so an unattended run is told
      # instead of ending on a stderr line nobody reads; the second stop is
      # accepted, because the counter can never advance and a block that
      # repeats would hold the session forever. The state file is untouched
      # both times, and the sidecar that remembers the first delivery sits
      # beside it.
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      hb_out2="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err2.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" != "block" ] \
        || ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'a line reading exactly ---' \
        || ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'could not advance the iteration counter' \
        || [ -n "$hb_out2" ] || [ ! -f "$hb_state" ] || [ ! -f "$hb_state.refused" ] \
        || ! grep -q 'could not advance the iteration counter' "$hb_tmp/hb_err.txt" \
        || ! grep -q 'could not advance the iteration counter' "$hb_tmp/hb_err2.txt"; then
        printf '%s: first %.160s | second %.80s\n' "$hb_hb4" "$hb_out" "$hb_out2"; cat "$hb_tmp/hb_err.txt"
        hb_hb4_ok=0
      fi
      rm -f "$hb_state.refused"
    done
    if [ "$hb_hb4_ok" = 1 ]; then
      pass "stop hook refuses to re-feed a state file whose opener is not exactly --- (trailing space, BOM), says so once as a block with the opener rule, then accepts (HB-4, F9)"
    else
      fault "stop hook re-fed a state file whose counter its rewrite could not advance, or did not deliver that refusal exactly once as a block carrying the opener rule"
    fi

    # HB-5: /jeffy 08 is a decimal budget. Bash arithmetic read the leading
    # zero as octal: 08 killed the hook after the counter had advanced, with
    # no re-feed, and 010 counted as eight, which also annulled the +2 window.
    hb_write_state sess-1 1 08
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^iteration: 2$' "$hb_state" \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'RUN STATE: iteration 2 of 8; 6 remain after it'; then
      pass "stop hook re-feeds a budget written with a leading zero (08) instead of dying on it as bad octal (HB-5)"
    else
      printf '%s\n' "$hb_out"; cat "$hb_tmp/hb_err.txt"
      fault "stop hook died on, or miscounted, max_iterations 08"
    fi
    hb_write_state sess-1 1 010
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'RUN STATE: iteration 2 of 10; 8 remain after it'; then
      pass "stop hook counts max_iterations 010 as ten, not octal eight (HB-5)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook computed the remaining budget of max_iterations 010 in octal"
    fi

    # P1-74 (1.25.0): the refeed key. Without it, or with any value but
    # pointer, the reason opens with the prompt file's text, as every receipt
    # was earned; with `refeed: pointer` it opens with a pointer at that file
    # and carries no prompt text, while RUN STATE rides in both. The default
    # arm is compared to a `refeed: full` arm byte for byte, so the flag's
    # absence and its explicit default cannot drift apart.
    hb_rf_head="$(head -c 60 "$hb_tmp/prompt.txt")"
    hb_rf_ptr='Iteration rules: follow the iteration prompt at '
    hb_write_state sess-1 1 3
    hb_rf_default="$(hb_run sess-1 'still working' '' | jq -r '.reason')"
    hb_write_state sess-1 1 3
    hb_state_addkey 'refeed: full'
    hb_rf_full="$(hb_run sess-1 'still working' '' | jq -r '.reason')"
    hb_write_state sess-1 1 3
    hb_state_addkey 'refeed: pointer'
    hb_rf_pointer="$(hb_run sess-1 'still working' '' | jq -r '.reason')"
    if [ -n "$hb_rf_default" ] && [ "$hb_rf_default" = "$hb_rf_full" ] \
      && [ "${hb_rf_default#"$hb_rf_head"}" != "$hb_rf_default" ] \
      && ! printf '%s' "$hb_rf_default" | grep -qF -- "$hb_rf_ptr" \
      && printf '%s' "$hb_rf_default" | grep -qF 'RUN STATE: iteration 2 of 3'; then
      pass "stop hook re-feeds the prompt text by default, and refeed: full is byte-identical to no key (P1-74)"
    else
      printf 'default: %.200s\nfull: %.200s\n' "$hb_rf_default" "$hb_rf_full"
      fault "stop hook's default re-feed does not open with the prompt text, or refeed: full differs from no key"
    fi
    if [ "${hb_rf_pointer#"$hb_rf_ptr"}" != "$hb_rf_pointer" ] \
      && printf '%s' "$hb_rf_pointer" | grep -qF -- "$hb_tmp/prompt.txt" \
      && ! printf '%s' "$hb_rf_pointer" | grep -qF -- "$hb_rf_head" \
      && printf '%s' "$hb_rf_pointer" | grep -qF 'RUN STATE: iteration 2 of 3'; then
      pass "stop hook under refeed: pointer re-feeds run state and a pointer at the prompt path, no prompt text (P1-74)"
    else
      printf 'pointer: %.300s\n' "$hb_rf_pointer"
      fault "stop hook under refeed: pointer did not re-feed the pointer sentence with the prompt path and RUN STATE, or still carried the prompt text"
    fi

    hb_write_state sess-1 1 3
    rm -f "$hb_tmp/prompt.txt"
    hb_out="$(hb_run sess-1 'still working' '' 2>/dev/null)"
    # The pointer is the assertion: empty stdout and a deleted state file are
    # what every run-ending path leaves, and hb_end_clean cannot see "ending
    # the loop", so without it this passed for any ending at all.
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ]       && grep -qF "iteration prompt missing at $hb_tmp/prompt.txt" "$hb_tmp/hb_err_cap.txt"; then
      pass "stop hook ends the loop when the prompt file is missing, and says which file (state deleted, stop allowed)"
    else
      fault "stop hook mishandled a missing prompt file, or ended the loop without naming it"
    fi

    # --- v1.5.0 Phase 1 expectations (E1, E6, E7, E8) --------------------
    # These cases state the planned parser, counting, and hygiene behavior
    # and are written before the hook changes that satisfy them, so several
    # are red against the v1.4.1 hook by design. Each names the corpus loss
    # it exists to prevent. The missing-prompt case above deleted the prompt
    # file; every re-feed below needs it back.
    printf 'Do the jeffy iteration now.' > "$hb_tmp/prompt.txt"

    if command -v git >/dev/null 2>&1; then
      # The promise path only means anything inside a repository - the
      # converged-hash check has to certify a real commit - and a dedicated
      # sandbox keeps these fixtures clear of the stall and archive
      # scenarios above.
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/p1proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude"
      hb_git init -q -b main
      printf 'v1\n' > "$hb_proj/product.txt"
      hb_write_evaluator_artifact
      hb_git add product.txt .jeffy >/dev/null
      hb_git commit -q -m c1
      hb_p1_c1="$(hb_git rev-parse HEAD)"
      hb_p1_row='- [x] core: swept at abc1234 - all entry points probed'
      hb_write_journal 1 3

      # E1: the Converged line is prose a model writes, so the parser must
      # tolerate the markdown shapes it actually produces - a list marker,
      # and a hash in backticks. The column-zero anchor cost bat two
      # declarations and the run its last two iterations.
      hb_write_state sess-1 1 3
      hb_write_plan_full none "$hb_p1_row"
      hb_write_backlog '' "- Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a Converged line written as a markdown list item"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a list-form Converged line that names HEAD"
      fi

      hb_write_state sess-1 1 3
      hb_write_backlog '' '- Converged: `'"$hb_p1_c1"'` - 2026-01-01'
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a Converged line whose hash is wrapped in backticks"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a backticked Converged hash that names HEAD"
      fi

      # The other list marker markdown produces, alone and combined with the
      # backticked hash: the parser tolerates the shapes models write, so
      # every one of them is pinned rather than assumed.
      hb_write_state sess-1 1 3
      hb_write_backlog '' "* Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a Converged line written with a star list marker"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a star-marker Converged line that names HEAD"
      fi

      hb_write_state sess-1 1 3
      hb_write_backlog '' '* Converged: `'"$hb_p1_c1"'` - 2026-01-01'
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a Converged line carrying both a list marker and a backticked hash"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a Converged line combining a list marker with a backticked hash"
      fi

      # The line's second field reached git verbatim, so any rev expression
      # was a commit: Converged: HEAD made every certified-tree test HEAD
      # against HEAD, and the metrics recorded HEAD as the converged commit.
      # A branch with a hexadecimal name is the same expression in disguise.
      # An abbreviated hash that resolves is the legal short form.
      hb_git branch -q cafe1234 >/dev/null 2>&1
      hb_p1_revs=""
      for hb_p1_rev in HEAD @ main cafe1234; do
        hb_write_state sess-1 1 3
        hb_write_backlog '' "Converged: $hb_p1_rev - 2026-01-01"
        hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
        if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'by its hexadecimal hash'; then
          hb_p1_revs="$hb_p1_revs $hb_p1_rev"
        fi
        rm -f "$hb_state"
      done
      hb_git branch -q -D cafe1234 >/dev/null 2>&1
      if [ "$hb_p1_revs" = " HEAD @ main cafe1234" ]; then
        pass "stop hook rejects a Converged line naming a rev expression (HEAD, @, a branch, a hex-named branch)"
      else
        fault "stop hook accepted a Converged line naming a rev expression instead of a hash (refused only:${hb_p1_revs:- none})"
      fi

      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: $(hb_git rev-parse --short=7 HEAD) - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a Converged line naming an abbreviated hash that resolves"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a Converged line naming a seven-character hash of HEAD"
      fi

      # A SHA-256 repository names every commit with 64 hexadecimal
      # characters. The field was capped at 40, so no declaration there could
      # ever be accepted, and the refusal asked for "7 to 40" against prompts
      # that ask for the full hash. 80 characters is no hash in either format.
      hb_write_state sess-1 1 3
      hb_write_backlog '' "Converged: ${hb_p1_c1}${hb_p1_c1} - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ]         && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'by its hexadecimal hash'         && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF '7 to 64 hexadecimal characters'; then
        pass "stop hook refuses a hexadecimal field longer than any hash and asks for 7 to 64 characters"
      else
        printf '%s
' "$hb_out"
        fault "stop hook did not refuse an over-long hexadecimal field under the 7-to-64 rule"
      fi
      rm -f "$hb_state"
      if git init -q -b main --object-format=sha256 "$hb_tmp/p1sha" >/dev/null 2>&1; then
        hb_p1_proj="$hb_proj"
        hb_proj="$hb_tmp/p1sha"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
        mkdir -p "$hb_proj/.claude"
        printf 'v1
' > "$hb_proj/product.txt"
        hb_write_evaluator_artifact
        hb_git add product.txt .jeffy >/dev/null
        hb_git commit -q -m c1
        hb_p1_sha="$(hb_git rev-parse HEAD)"
        hb_write_journal 1 3
        hb_write_state sess-1 1 3
        hb_write_plan_full none "$hb_p1_row"
        hb_write_backlog '' "Converged: $hb_p1_sha - 2026-01-01"
        hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
        if [ "${#hb_p1_sha}" -eq 64 ] && [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
          pass "stop hook accepts a Converged line naming the 64-character hash of a SHA-256 repository"
        else
          printf '%s
' "$hb_out"
          fault "stop hook refused the full commit hash of a SHA-256 repository"
        fi
        rm -f "$hb_state"
        hb_proj="$hb_p1_proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      else
        skip "SHA-256 Converged-hash scenario (this git has no --object-format=sha256)"
      fi

      # E1: a backticked Command payload reaches bash -c as command
      # substitution, which runs the command's own output as a command -
      # exit 127, and the shape that killed declarations on bat, dayjs,
      # fasthttp, and pyportfolioopt. The wrapping pair is stripped.
      hb_write_state sess-1 1 3
      # The backticks are the fixture, not an expansion: the payload has to
      # reach the hook wrapped in literal backticks, exactly as written.
      # shellcheck disable=SC2016
      hb_write_plan_full '`echo ok`' "$hb_p1_row"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook strips wrapping backticks from the Command line and runs the command"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook fed a backticked Command line to bash -c as command substitution"
      fi

      # E1: a Command line carrying an annotation is not runnable shell.
      # The hook must say so instead of executing it and reporting the
      # syntax error as a mystery exit 2 (ta, yfinance, bat), and must
      # never guess which trailing text was annotation - so nothing runs.
      rm -f "$hb_proj/p1-side.txt"
      hb_write_state sess-1 1 3
      hb_write_plan_full 'printf p1 > p1-side.txt (419 tests)' "$hb_p1_row"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'not runnable shell' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'bash -n' \
        && [ ! -f "$hb_proj/p1-side.txt" ] \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook reports a non-runnable Command line as a bash -n violation without executing it"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook executed a Command line that is not runnable shell"
      fi

      # E1: with the bare-first-line fallback deleted, prose is never shell.
      # A Verify section that names no Command line used to skip the check
      # with a stderr note, so the converged stop ran no gate and said so
      # nowhere the run reads; the ungated form is `Command: none`, and a
      # section that does not say it is refused.
      hb_write_state sess-1 1 3
      printf '# Plan\n\n## Verify command\nRun the full suite before declaring; see CONTRIBUTING.md.\n\n## Surface inventory\n%s\n' "$hb_p1_row" > "$hb_proj/PLAN.md"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'carries no Command line' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook refuses a declaration whose Verify section has no Command line"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook accepted a declaration whose Verify section names no Command line, with no gate run"
      fi
      rm -f "$hb_state"

      # The other empty payload: a Command line holding a bare pair of
      # backticks is empty only after the strip, and it is a different edit
      # to PLAN.md than a section with no Command line at all, so the refusal
      # has to name the line rather than deny it exists.
      hb_write_state sess-1 1 3
      # shellcheck disable=SC2016
      hb_write_plan_full '``' "$hb_p1_row"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'carries an empty Command line'; then
        pass "stop hook refuses a Command line emptied by the backtick strip as an empty Command line"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook misdiagnosed a Command line emptied by the backtick strip"
      fi
      rm -f "$hb_state"

      # The fallback's own target shape - a bare command as the section's
      # first non-empty line - proves the deletion: the marker must not
      # exist afterwards, so nothing was executed.
      rm -f "$hb_proj/p1-prose-ran.txt"
      hb_write_state sess-1 1 3
      printf '# Plan\n\n## Verify command\ntouch p1-prose-ran.txt\n\n## Surface inventory\n%s\n' "$hb_p1_row" > "$hb_proj/PLAN.md"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] && [ ! -f "$hb_proj/p1-prose-ran.txt" ]; then
        pass "stop hook no longer executes a bare first line as the Verify command (fallback deleted)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook executed an unlabeled first line as the Verify command"
      fi
      rm -f "$hb_proj/p1-prose-ran.txt" "$hb_state"

      # The hook and the wrapper read one Command. The hook wanted the space
      # after the colon, so `Command:false` was no Command at all here - the
      # converged stop ran nothing - while the wrapper had been running it
      # red every iteration.
      hb_write_state sess-1 1 3
      printf '# Plan\n\n## Verify command\nCommand:false\n\n## Surface inventory\n%s\n' "$hb_p1_row" > "$hb_proj/PLAN.md"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'the Verify command (false) exited 1'; then
        pass "stop hook runs a Command line written with no space after the colon, as the wrapper does"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read Command:false as no Command line and ran no gate at the converged stop"
      fi
      rm -f "$hb_state"

      # A heading that goes on past its name is still the section: byte-exact,
      # "## Verify command (the gate)" or one trailing space hid the Command
      # line and both oracle lines, and the declaration passed unverified.
      hb_write_state sess-1 1 3
      printf '# Plan\n\n## Verify command (the gate) \nCommand: exit 3\n\n## Surface inventory\n%s\n' "$hb_p1_row" > "$hb_proj/PLAN.md"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'the Verify command (exit 3) exited 3'; then
        pass "stop hook runs the Command under a suffixed Verify command heading"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook lost the Command line under a Verify command heading that goes on past its name"
      fi
      rm -f "$hb_state"

      hb_write_state sess-1 1 3
      printf '# Plan\n\n## Verify command \nCommand: none\nEnvironment fingerprint: linux, bash 5\n\n## Surface inventory\n%s\n' "$hb_p1_row" > "$hb_proj/PLAN.md"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'but no Oracle class line'; then
        pass "stop hook reads the oracle lines under a Verify command heading with a trailing space"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook skipped the oracle declaration check under a Verify command heading with a trailing space"
      fi
      rm -f "$hb_state"

      # The legal neighbours: a green Command with no space after the colon
      # and the ungated form in the capitalisation the wrapper has always
      # taken both still close. A PLAN.md with no section at all is refused
      # (driven beside the section reader's fixtures).
      hb_p1_legal=""
      for hb_p1_sec in '## Verify command\nCommand:true\n\n' '## Verify command\nCommand: None  \n\n'; do
        hb_write_state sess-1 1 3
        # shellcheck disable=SC2059  # the section is a format fragment on purpose
        printf "# Plan\n\n$hb_p1_sec## Surface inventory\n%s\n" "$hb_p1_row" > "$hb_proj/PLAN.md"
        hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
        hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
        if [ -z "$hb_out" ] && [ ! -f "$hb_state" ]; then hb_p1_legal="${hb_p1_legal}y"; else hb_p1_legal="${hb_p1_legal}n"; printf '%s\n' "$hb_out"; fi
        rm -f "$hb_state"
      done
      if [ "$hb_p1_legal" = "yy" ]; then
        pass "stop hook still closes on Command:true and on Command: None"
      else
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook refused a legal Verify section (Command:true, Command: None: $hb_p1_legal)"
      fi

      # A failing suite behind a pipe: the converged stop ran the Command
      # without pipefail, so `| tee verify.log` - which the truncator lint
      # above does not name - reported tee's status and the declaration was
      # accepted over failing tests.
      hb_p1_pipe=""
      for hb_p1_stage in 'tee verify.log' 'grep -v noise' 'sort'; do
        hb_write_state sess-1 1 3
        hb_write_plan_full "bash -c \"echo 3 failed; exit 1\" | $hb_p1_stage" "$hb_p1_row"
        hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
        hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
        if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF "| $hb_p1_stage) exited 1"; then
          hb_p1_pipe="${hb_p1_pipe}y"
        else
          hb_p1_pipe="${hb_p1_pipe}n"; printf '%s\n' "$hb_out"
        fi
        rm -f "$hb_state" "$hb_proj/verify.log"
      done
      if [ "$hb_p1_pipe" = "yyy" ]; then
        pass "stop hook refuses a declaration whose suite fails behind a pipe (tee, grep -v, sort)"
      else
        fault "stop hook accepted a declaration over a suite that failed behind a pipe (tee, grep -v, sort: $hb_p1_pipe)"
      fi

      # The legal neighbours: a green piped Command still closes, and so does
      # a green gate whose last stage closes the pipe early - the stage
      # feeding it dies of SIGPIPE, which pipefail would report as exit 141.
      hb_p1_legal=""
      for hb_p1_cmd in 'echo 5 passed | tee verify.log' 'seq 1 200000 | grep -q 5'; do
        hb_write_state sess-1 1 3
        hb_write_plan_full "$hb_p1_cmd" "$hb_p1_row"
        hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
        hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
        if [ -z "$hb_out" ] && [ ! -f "$hb_state" ]; then hb_p1_legal="${hb_p1_legal}y"; else hb_p1_legal="${hb_p1_legal}n"; printf '%s\n' "$hb_out"; fi
        rm -f "$hb_state" "$hb_proj/verify.log"
      done
      if [ "$hb_p1_legal" = "yy" ]; then
        pass "stop hook still closes on a green piped Command and on a green gate ending in grep -q"
      else
        fault "stop hook refused a green piped Command (tee, grep -q: $hb_p1_legal)"
      fi

      # Exit 141 at the converged stop is named as SIGPIPE with the way out,
      # an ordinary failure is not, and the way out works.
      hb_write_state sess-1 1 3
      hb_write_plan_full 'bash -c "exit 141"' "$hb_p1_row"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      hb_p1_141="$(printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null)"
      rm -f "$hb_state"
      hb_write_state sess-1 1 3
      hb_write_plan_full 'bash -c "exit 1"' "$hb_p1_row"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if printf '%s' "$hb_p1_141" | grep -qF 'exited 141, which is SIGPIPE'         && printf '%s' "$hb_p1_141" | grep -qF 'set +o pipefail'         && [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ]         && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'SIGPIPE'; then
        pass "stop hook names a Verify command that exits 141 as SIGPIPE under pipefail, and an exit 1 as plain failure"
      else
        printf '%s
%s
' "$hb_p1_141" "$hb_out"
        fault "stop hook did not diagnose exit 141 as SIGPIPE, or diagnosed an ordinary failure as one"
      fi
      rm -f "$hb_state"
      hb_write_state sess-1 1 3
      hb_write_plan_full 'set +o pipefail; bash -c "exit 1" | sort' "$hb_p1_row"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ]; then
        pass "stop hook runs a Command that opens with set +o pipefail as written"
      else
        printf '%s
' "$hb_out"
        fault "stop hook ignored set +o pipefail at the head of the Command"
      fi
      rm -f "$hb_state"

      # Regression guard for the bash -n check: parentheses inside quotes
      # are legitimate shell and must still run. The check rejects
      # unparsable lines, not lines that merely look annotated.
      hb_write_state sess-1 1 3
      hb_write_plan_full "test -n 'ok (419 tests)'" "$hb_p1_row"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook still runs a Command line whose parentheses are quoted"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a runnable Command line carrying quoted parentheses"
      fi

      # Trailing spaces are a markdown hard break, a shape real PLAN.md
      # files carry, and they sit outside the closing backtick where they
      # defeat a strip anchored on both ends. The payload is trimmed first.
      hb_write_state sess-1 1 3
      # shellcheck disable=SC2016
      hb_write_plan_full '`echo ok` ' "$hb_p1_row"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook trims whitespace around the Command payload before stripping backticks"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let trailing whitespace defeat the Command-line backtick strip"
      fi

      # The strip pairs the two ends, so a payload whose first and last
      # backticks belong to two different substitutions must be left alone:
      # stripping re-pairs them into a command nobody wrote, and it parses,
      # so bash -n cannot catch it. Written as-is the payload creates
      # p1-tick.txt; re-paired it creates a differently named file instead
      # and still exits 0, so only the marker tells the two apart.
      rm -f "$hb_proj"/p1-tick.txt*
      hb_write_state sess-1 1 3
      # shellcheck disable=SC2016
      hb_write_plan_full '`touch p1-tick.txt` true `true`' "$hb_p1_row"
      hb_write_backlog '' "Converged: $hb_p1_c1 - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && [ -f "$hb_proj/p1-tick.txt" ]; then
        pass "stop hook leaves a Command payload with interior backticks exactly as written"
      else
        printf '%s\n' "$hb_out"
        ls "$hb_proj"
        fault "stop hook re-paired backticks belonging to two different substitutions"
      fi
      rm -f "$hb_proj"/p1-tick.txt*

      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    else
      skip "Converged-line and Command-line scenarios (git not on PATH)"
    fi

    # E6: the archive counter must anchor on real entries. journal-default's
    # unfenced grammar example begins "## iter <i>/<N>", so a naive count of
    # "^## iter " counts a line that is not an entry: the baseline inflates
    # by one every turn and a real loss of one entry reads as no change.
    hb_write_archive_tpl() { # $1 entry count, $2 'template' to prepend journal-default's unfenced grammar example
      {
        printf '# Journal archive\n\n'
        if [ "${2:-}" = template ]; then
          printf '## iter <i>/<N> | <run-id> | <YYYY-MM-DD> | <task-id or AUDIT or RATCHET or WRAPUP or SALVAGE or ROTATION> | <done|blocked|audit|converged|salvage|rotation>\n\n'
        fi
        hb_i=1
        while [ "$hb_i" -le "$1" ]; do
          printf '## iter %s/9 | sess-1-000000 | 2026-01-01 | T%s | done\n\nTask: t.\n\n' "$hb_i" "$hb_i"
          hb_i=$((hb_i + 1))
        done
      } > "$hb_proj/JOURNAL-archive.md"
    }
    hb_write_backlog ''
    hb_write_journal 1 3

    hb_write_archive_tpl 3 template
    hb_write_state_extra sess-1 1 3 'last_archive: 3'
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md' \
      && grep -q '^last_archive: 3$' "$hb_state"; then
      pass "stop hook counts archive entries strictly, excluding the grammar-example line"
    else
      printf '%s\n' "$hb_out"
      grep '^last_archive: ' "$hb_state"
      fault "stop hook counted journal-default's grammar example as an archived entry"
    fi

    # Migration: a baseline recorded by the naive counter includes the
    # template line, so the strict counter must not read the correction as
    # loss. The escape is one-shot and says so on stderr: the same re-feed
    # stores the strict baseline and stamps archive_migrated on the state.
    hb_write_archive_tpl 2 template
    hb_write_state_extra sess-1 1 3 'last_archive: 3'
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md' \
      && grep -q 'migrated a legacy JOURNAL-archive.md baseline' "$hb_tmp/hb_err.txt" \
      && grep -q '^last_archive: 2$' "$hb_state" \
      && grep -q '^archive_migrated: 1$' "$hb_state"; then
      pass "stop hook migrates a template-inflated archive baseline once and records the migration"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err.txt"
      grep '^last_archive: \|^archive_migrated: ' "$hb_state"
      fault "stop hook mishandled a legacy archive baseline that counted the grammar example"
    fi

    # The blind spot the flag closes: the archive still carries the template
    # line after migration, so a permanent naive escape would swallow every
    # later loss of exactly one entry. With the flag set, the strict count
    # alone decides and the loss is named.
    hb_write_archive_tpl 2 template
    hb_write_state_extra sess-1 1 3 'last_archive: 3' 'archive_migrated: 1'
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md fell from 3 entries to 2' \
      && grep -q '^last_archive: 2$' "$hb_state" \
      && grep -q '^archive_migrated: 1$' "$hb_state"; then
      pass "stop hook catches a one-entry archive loss after migration (the template line stops excusing it)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let a migrated template-carrying archive hide a one-entry loss"
    fi

    # Loss detection keeps its teeth: no template, two entries, a baseline
    # of three is a destroyed rotation and must still be named.
    hb_write_archive_tpl 2
    hb_write_state_extra sess-1 1 3 'last_archive: 3'
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL-archive.md fell from 3 entries to 2' \
      && grep -q '^last_archive: 2$' "$hb_state"; then
      pass "stop hook still catches a genuine archive loss under the strict count"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook lost its archive-loss detection to the strict count"
    fi
    rm -f "$hb_proj/JOURNAL-archive.md"

    # E7: a user interrupt desyncs the iteration counter from the journal,
    # and the run then writes two primary entries under one index - observed
    # on fasthttp at 10/10, where per-iteration accounting went silently
    # wrong. Warn only: the note rides the re-feed, no state surgery.
    hb_write_journal_entries \
      '## iter 1/3 | sess-1-000000 | 2026-01-01 | T1 | done' \
      '## iter 2/3 | sess-1-000000 | 2026-01-01 | T2 | done'
    hb_write_state sess-1 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'iter 2/3' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'desynced' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook flags a re-feed into an index that already holds a primary entry"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook re-fed an already-occupied iteration index without a hygiene note"
    fi

    # The bound on that check: a state file older than started_at has no run
    # token, so the run id is the bare session prefix every run of the session
    # shares. An earlier run's entry at the next index is then not a desync,
    # and the note would ride every re-feed of an upgraded run.
    hb_write_journal_entries \
      '## iter 1/3 | sess-1 | 2026-01-01 | T1 | done' \
      '## iter 2/3 | sess-1 | 2026-01-01 | T2 | done'
    {
      printf -- '---\n'
      printf 'session_id: sess-1\n'
      printf 'iteration: 1\n'
      printf 'max_iterations: 3\n'
      printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
      printf 'focus: speed\n'
      printf 'completion_promise: JEFFY CONVERGED\n'
      printf -- '---\n'
      printf 'Jeffy loop state.\n'
    } > "$hb_state"
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'desynced' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook skips the duplicate-index check when the state file carries no run token"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read an earlier run's entry as a desync on a state file with no run token"
    fi

    # E8: the state schema grows additively. The awk rewriter must carry
    # extension_granted and any key it has never heard of through untouched,
    # so an old state file stays valid and a new one survives every re-feed.
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 'extension_granted: 1' 'unknown_future_key: x'
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^extension_granted: 1$' "$hb_state" \
      && grep -q '^unknown_future_key: x$' "$hb_state" \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook state rewrite preserves extension_granted and unknown keys verbatim"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook dropped an additive state key on the re-feed"
    fi

    # --- v1.5.0 Phase 2 expectations (E3, E4, E5) ------------------------
    # Run-state telemetry on every re-feed, the one-time closing extension,
    # and a machine-checked evaluator verdict at the declaration. Written
    # before the hook changes that satisfy them, so most are red against the
    # Phase 1 hook by design. Each names the corpus loss it exists to
    # prevent.

    # The telemetry counts open rows per section, so the ledger fixture has
    # to differ per section and hb_write_backlog only fills Now. The closed
    # row in each section is the discriminator: a count that reads every
    # list line rather than the open ones gets a different answer.
    hb_write_backlog_counts() { # $1 open in Now, $2 open in Next, $3 open in Later
      {
        printf '# Backlog\n\n'
        hb_sec=1
        for hb_n in "$1" "$2" "$3"; do
          case "$hb_sec" in
            1) printf '## Now\n\n' ;;
            2) printf '## Next\n\n' ;;
            3) printf '## Later\n\n' ;;
          esac
          hb_i=1
          while [ "$hb_i" -le "$hb_n" ]; do
            printf -- '- [ ] S%s%s: open task\n' "$hb_sec" "$hb_i"
            hb_i=$((hb_i + 1))
          done
          printf -- '- [x] S%sD: closed task\n\n' "$hb_sec"
          hb_sec=$((hb_sec + 1))
        done
        printf '## Converged\n\n'
      } > "$hb_proj/BACKLOG.md"
    }

    # E3: the model reads the last three journal entries and owns no
    # arithmetic, so the budget is felt rather than computed - "the budget
    # arithmetic should have been done at iteration 7, not felt at iteration
    # 9" (pyportfolioopt), and dayjs run 7 spent three iterations on four
    # tasks it was already arithmetically short of. The hook holds every
    # number involved and states them on every re-feed.
    hb_write_journal 1 3
    hb_write_backlog_counts 2 1 0
    hb_write_plan_full none \
      '- [ ] alpha: unswept' \
      '- [ ] beta: unswept' \
      '- [ ] gamma: unswept' \
      '- [x] delta: swept at abc1234 - all entry points probed' \
      '- [~] epsilon: unreachable on this host - no arm64 runner'
    hb_write_state sess-1 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'RUN STATE: iteration 2 of 3; 1 remain after it' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'open tasks Now 2 Next 1 Later 0' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'unswept rows 3' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'jeffy v' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook states the run arithmetic on a mid-budget re-feed (iterations, open tasks per section, unswept rows)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook re-fed without the RUN STATE telemetry (the model owns the budget arithmetic again)"
    fi

    # The endgame is the case the telemetry exists for: an empty ledger and
    # a swept inventory still need two to three iterations of ceremony, and
    # a run that does not know that spends them and dies mid-declaration.
    hb_write_backlog_counts 0 0 0
    hb_write_plan_full none \
      '- [x] delta: swept at abc1234 - all entry points probed' \
      '- [~] epsilon: unreachable on this host - no arm64 runner'
    hb_write_state sess-1 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'unswept rows 0' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Only the convergence sequence remains' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'plan the remaining 1 accordingly'; then
      pass "stop hook names the convergence sequence when the ledger is empty and every row is swept"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook left the endgame cost unstated on an empty ledger"
    fi

    # Telemetry is an accounting aid, never a gate: a project missing the
    # files it counts from re-feeds exactly as before, with the fields it
    # could not compute simply absent.
    rm -f "$hb_proj/BACKLOG.md" "$hb_proj/PLAN.md"
    hb_write_state sess-1 1 3
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'RUN STATE: iteration 2 of 3; 1 remain after it' \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'open tasks' \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'unswept rows' \
      && grep -q '^iteration: 2$' "$hb_state"; then
      pass "stop hook omits the telemetry fields it cannot compute without BACKLOG.md or PLAN.md (re-feed unchanged)"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err.txt"
      fault "stop hook let missing telemetry sources change the re-feed"
    fi

    # E4: six of fourteen dayjs and pyportfolioopt runs died at the tail
    # with the work done and only the declaration outstanding. When the
    # ledger is empty and the inventory swept, the run is inside the
    # convergence sequence, and the hook grants it two more iterations -
    # once, mechanically, on conditions it already computes.
    hb_write_journal 3 3
    hb_write_backlog_counts 0 0 0
    hb_write_plan_full none \
      '- [x] core: swept at abc1234 - all entry points probed' \
      '- [~] plots: unreachable on this host - no display'
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CLOSING EXTENSION' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'This is jeffy iteration 4 of 5' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'RUN STATE: iteration 4 of 5; 1 remain after it' \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION HYGIENE' \
      && grep -q '^iteration: 4$' "$hb_state" \
      && grep -q '^max_iterations: 5$' "$hb_state" \
      && grep -q '^extension_granted: 1$' "$hb_state"; then
      pass "stop hook grants the one-time closing extension at budget exhaustion with an empty ledger and a swept inventory"
    else
      printf '%s\n' "$hb_out"
      grep '^iteration: \|^max_iterations: \|^extension_granted: ' "$hb_state" 2>/dev/null
      fault "stop hook ended a run that had only its convergence sequence left"
    fi

    # Same shape, but the run has spent every invocation any cap could grant.
    # There is no convergence sequence left for the window to buy - it cannot
    # re-invoke, so it cannot produce the verdict a declaration needs - and
    # two more iterations would only move the same blocked ending two turns
    # later. Bounded at the absolute cap for the same reason the declaration
    # check is: below it a legal endgame still exists, and the extension is
    # exactly what pays for it.
    hb_write_journal_entries \
      '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
      '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.' \
      '## iter 3/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - three.'
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook withholds the closing extension from a run past every invocation cap"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook extended a run that could no longer produce a verdict to declare on"
    fi
    hb_write_journal 3 3

    # The bound: the flag is the whole of it. A run that already took its
    # extension ends at the new budget exactly the way it ended at the old
    # one, so the escape cannot be taken twice.
    hb_write_state_extra sess-1 3 3 'extension_granted: 1'
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook ends the run at budget exhaustion when the closing extension was already granted"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook granted a second closing extension"
    fi

    # P0-9: the grant tested the severity floor and the swept map and never
    # the third closing precondition - a clean full audit on this run's
    # record - so the 1.15.1 self-run was granted a window whose one legal
    # move was missing and ended unconverged with iterations unused. What
    # the hook can derive fail-open is existence: no AUDIT entry for this
    # run means no clean audit can possibly be on record. The re-feed into
    # the final iteration then names the closing audit as the only legal
    # spend, and a window granted without one says plainly that no
    # declaration is possible inside it. Controls prove an on-record audit
    # silences both, so neither note can become ambient noise.
    hb_write_journal 1 3
    rm -f "$hb_proj/JOURNAL-archive.md"
    hb_write_backlog_counts 0 0 0
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state sess-1 2 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'FINAL ITERATION:' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'closing full audit rather than a WRAPUP'; then
      pass "stop hook tells the final iteration to audit when the audit is the missing closing precondition (P0-9)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook fed the final iteration nothing about the audit its closing sequence still needs"
    fi
    rm -f "$hb_state"

    hb_write_journal_entries \
      '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Task: full audit; zero High and zero Medium in-envelope.'
    hb_write_state sess-1 2 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'FINAL ITERATION:'; then
      pass "stop hook leaves the final iteration alone when an audit is on this run's record (P0-9 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook nagged a run whose audit precondition is already met"
    fi
    rm -f "$hb_state"

    hb_write_journal 3 3
    rm -f "$hb_proj/JOURNAL-archive.md"
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CLOSING EXTENSION' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no declaration is possible inside this window'; then
      pass "stop hook says a granted window admits no declaration when no audit is on record (P0-9)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook granted a window without saying its declaration is unreachable"
    fi
    rm -f "$hb_state"

    hb_write_journal_entries \
      '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Task: full audit; zero High and zero Medium in-envelope.'
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CLOSING EXTENSION' \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no declaration is possible inside this window'; then
      pass "stop hook grants the window without the warning when an audit is on record (P0-9 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook warned about a missing audit that is on the record"
    fi
    rm -f "$hb_state"
    hb_write_journal 3 3

    # The conditions: blocking open work or an unswept row means the run is
    # not in its convergence sequence, and the budget is the budget. The
    # counts helper writes task lines with no severity at all, so this case
    # is also the fail-closed proof: a line the parse cannot read blocks the
    # grant exactly as the declaration's floor blocks on it (P0-4).
    hb_write_backlog_counts 1 0 0
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook ends the run at budget exhaustion while a task with no parseable severity is open (fails closed, no extension)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook extended a run past a task line whose severity it could not parse"
    fi

    # P0-4: the grant's ledger test is the severity floor, not an empty
    # ledger. The canonical endgame under P0-2 - swept map, zero open High
    # or Medium, carried Lows named on the record - is exactly the shape the
    # window exists for, and the raw-count test could never grant to it.
    # Live instance: claude-code-action attempt 2 run 3 reached its last
    # iteration carrying two accurately scored Lows with all 28 rows swept.
    hb_write_journal 3 3
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    {
      printf '# Backlog\n\n## Now\n\n'
      printf -- '- [ ] L1 (Low, docs, clarity): carried low one. Acceptance: x.\n'
      printf -- '- [ ] L2 (Low, tests, hygiene): carried low two. Acceptance: x.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n\n'
    } > "$hb_proj/BACKLOG.md"
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CLOSING EXTENSION' \
      && grep -q '^max_iterations: 5$' "$hb_state" \
      && grep -q '^extension_granted: 1$' "$hb_state" \
      && grep -q '^extension_lows: 2$' "$hb_state"; then
      pass "stop hook grants the closing extension over carried Lows (zero High/Medium, swept inventory) and records their count"
    else
      printf '%s\n' "$hb_out"
      grep '^iteration: \|^max_iterations: \|^extension_granted: ' "$hb_state" 2>/dev/null
      fault "stop hook refused the extension to the severity floor's own canonical endgame shape"
    fi

    # The floor's other face: one open Medium still refuses the grant.
    hb_write_journal 3 3
    hb_write_backlog '- [ ] M1 (Medium, runtime, correctness): open medium. Acceptance: x.' ''
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook still withholds the closing extension past an open Medium"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook granted a closing extension over an open Medium"
    fi

    # And the window granted with carried Lows must survive them: before
    # P0-4 the refill guard read the same raw counts, so the Lows the grant
    # accepted killed the window one turn later as a false refill. This
    # fixture carries no extension_lows key - the pre-1.11.0 granted shape -
    # so it also proves the Low-delta arm fails open where it cannot
    # evaluate, leaving the High/Medium arm as the only guard.
    hb_write_journal_entries '## iter 4/5 | sess-1-000000 | 2026-01-01 | T7 | done:::Task: closed T7.'
    {
      printf '# Backlog\n\n## Now\n\n'
      printf -- '- [ ] L1 (Low, docs, clarity): carried low one. Acceptance: x.\n'
      printf -- '- [ ] L2 (Low, tests, hygiene): carried low two. Acceptance: x.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n\n'
    } > "$hb_proj/BACKLOG.md"
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state_extra sess-1 4 5 'extension_granted: 1'
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^iteration: 5$' "$hb_state" \
      && ! grep -q 'refilled inside the closing extension' "$hb_tmp/hb_err.txt"; then
      pass "stop hook carries a granted window over its own carried Lows (no false refill)"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err.txt"
      fault "stop hook read the Lows a window was granted with as a refill and killed it"
    fi

    # The other face of the snapshot: a Low FILED inside the window - the
    # count rising above what the grant recorded - is discovered work the
    # prompt routes to the run report, and a ledger line for it is a genuine
    # refill. The window ends honestly, named as a new-Low refill.
    hb_write_journal_entries '## iter 4/5 | sess-1-000000 | 2026-01-01 | T8 | done:::Task: closed T8, filed discovered L2.'
    {
      printf '# Backlog\n\n## Now\n\n'
      printf -- '- [ ] L1 (Low, docs, clarity): carried low one. Acceptance: x.\n'
      printf -- '- [ ] L2 (Low, tests, hygiene): filed inside the window. Acceptance: x.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n\n'
    } > "$hb_proj/BACKLOG.md"
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state_extra sess-1 4 5 'extension_granted: 1' 'extension_lows: 1'
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
      && grep -q 'refilled inside the closing extension with new Low tasks' "$hb_tmp/hb_err.txt"; then
      pass "stop hook ends the window when a Low is filed inside it (count above the grant's snapshot)"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err.txt"
      fault "stop hook let a Low filed inside the window ride as carried"
    fi

    # And with the key present and no delta, the window continues: the
    # snapshot discriminates, it does not merely re-arm the old raw test.
    hb_write_journal_entries '## iter 4/5 | sess-1-000000 | 2026-01-01 | T8 | done:::Task: closed T8.'
    {
      printf '# Backlog\n\n## Now\n\n'
      printf -- '- [ ] L1 (Low, docs, clarity): carried low one. Acceptance: x.\n'
      printf -- '- [ ] L2 (Low, tests, hygiene): carried low two. Acceptance: x.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n\n'
    } > "$hb_proj/BACKLOG.md"
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state_extra sess-1 4 5 'extension_granted: 1' 'extension_lows: 2'
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^iteration: 5$' "$hb_state" \
      && ! grep -q 'refilled inside the closing extension' "$hb_tmp/hb_err.txt"; then
      pass "stop hook continues the window over exactly the Lows the grant recorded (snapshot discriminates)"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err.txt"
      fault "stop hook's Low snapshot fired without a delta"
    fi

    # The endgame-cost note reads the same severity count as the grant: a
    # run at zero High/Medium with a swept map is told the convergence
    # sequence's cost even when its carried Lows keep the raw counts
    # nonzero - the exact runs a note keyed to an empty ledger never
    # reached.
    hb_write_journal 1 3
    {
      printf '# Backlog\n\n## Now\n\n'
      printf -- '- [ ] L1 (Low, docs, clarity): carried low one. Acceptance: x.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n\n'
    } > "$hb_proj/BACKLOG.md"
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state sess-1 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Only the convergence sequence remains' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Open Lows are carried to the declaration'; then
      pass "stop hook states the endgame cost over carried Lows (severity count, not raw totals)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook kept the endgame-cost note from the canonical severity-floor endgame"
    fi
    rm -f "$hb_state"

    hb_write_backlog_counts 0 0 0
    hb_write_plan_full none \
      '- [x] core: swept at abc1234 - all entry points probed' \
      '- [ ] plots: unswept'
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook ends the run at budget exhaustion while the Surface inventory lists an unswept row (no extension)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook extended a run with unswept surface"
    fi

    # The once-only flag is written by the rewriter at the frontmatter close,
    # so a state file that never closes its frontmatter cannot record it: the
    # conditions stay true, the budget climbs by two every second turn, and
    # nothing ever accumulates to stop it. Every other condition here is the
    # accepting one, so the case turns on the missing second --- alone.
    hb_write_backlog_counts 0 0 0
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    {
      printf -- '---\n'
      printf 'session_id: sess-1\n'
      printf 'iteration: 3\n'
      printf 'max_iterations: 3\n'
      printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
      printf 'focus: speed\n'
      printf 'completion_promise: JEFFY CONVERGED\n'
      printf 'started_at: 2026-01-01T00:00:00Z\n'
      printf 'Jeffy loop state.\n'
    } > "$hb_state"
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "stop hook ends the run at budget exhaustion on a state file whose frontmatter never closes (no extension)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook granted a closing extension it could never record as granted"
    fi

    # The grant belongs to the budget boundary, not to everything past it. A
    # hand-lowered budget leaves the iteration already beyond max, and an
    # extension there re-feeds arithmetic that runs negative ("-5 remain
    # after it") straight to the model. Ending the run says nothing at all,
    # which is what the stderr and stdout assertions below check.
    hb_write_state sess-1 10 5
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
      && ! grep -q -- '-[0-9]' "$hb_tmp/hb_err.txt"; then
      pass "stop hook ends the run when the iteration is already past max (no extension, no negative arithmetic)"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err.txt"
      fault "stop hook extended a run whose iteration had already passed its budget"
    fi

    # The near-death shape bat actually died of: the promise fires at the
    # last iteration and a check rejects it, so today the run ends with the
    # rejection on stderr and nobody to read it. The violation and the
    # extension ride the same re-feed.
    hb_write_journal 3 3
    hb_write_backlog_counts 0 0 0
    hb_write_plan_full 'exit 3' '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exited 3' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CLOSING EXTENSION' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'RUN STATE: iteration 4 of 5' \
      && ! grep -q 'budget is spent' "$hb_tmp/hb_err.txt" \
      && grep -q '^iteration: 4$' "$hb_state" \
      && grep -q '^max_iterations: 5$' "$hb_state" \
      && grep -q '^extension_granted: 1$' "$hb_state"; then
      pass "stop hook grants the closing extension when a promise is rejected at the last iteration (violation rides the re-feed)"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err.txt"
      fault "stop hook discarded a repairable convergence rejection at the budget"
    fi

    # E8 round trip: the extension writes two keys the rewriter now owns,
    # and every ordinary re-feed after it must leave both exactly as it
    # found them. A max_iterations the rewriter rewrites unconditionally
    # would extend the run again on every turn.
    hb_write_journal 3 3
    hb_write_backlog_counts 0 0 0
    hb_write_plan_full none '- [x] core: swept at abc1234 - all entry points probed'
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    hb_out2=""
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^max_iterations: 5$' "$hb_state"; then
      hb_write_journal 4 5
      hb_out2="$(hb_run sess-1 'still working' '')"
    fi
    if [ -n "$hb_out2" ] \
      && [ "$(printf '%s' "$hb_out2" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out2" | jq -r '.reason' | grep -qF 'CLOSING EXTENSION' \
      && printf '%s' "$hb_out2" | jq -r '.reason' | grep -qF 'RUN STATE: iteration 5 of 5; 0 remain after it' \
      && grep -q '^iteration: 5$' "$hb_state" \
      && grep -q '^max_iterations: 5$' "$hb_state" \
      && grep -q '^extension_granted: 1$' "$hb_state"; then
      pass "stop hook carries the granted extension through later re-feeds untouched (only the iteration advances)"
    else
      printf '%s\n%s\n' "$hb_out" "$hb_out2"
      grep '^iteration: \|^max_iterations: \|^extension_granted: ' "$hb_state" 2>/dev/null
      fault "stop hook did not round-trip max_iterations and extension_granted after granting the extension"
    fi
    rm -f "$hb_state"

    # B: a Verify command ending in a truncator reports the truncator's exit
    # status, not the suite's - libuv's first suite run reported exit 0 over
    # 13 failing tests. The hook must refuse the declaration and name it.
    hb_proj="$hb_tmp/proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
    hb_write_journal 2 3
    hb_write_backlog "" ""
    hb_write_plan 'false | tail -n 1'
    hb_write_state sess-1 2 3
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ends in tail' \
      && [ -f "$hb_state" ]; then
      pass "stop hook rejects a Verify command whose last pipeline stage is a truncator"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a truncator-terminated Verify command (exit status is tail's, not the suite's)"
    fi
    # The lint fires only when a pipe exists: a bare 'cat file' gate is the
    # user's own legitimate command and its exit status is its own.
    hb_write_journal 2 3
    hb_write_plan 'true'
    hb_write_state sess-1 2 3
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ ! -f "$hb_state" ]; then
      pass "stop hook still accepts a pipe-free Verify command at the converged stop"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook rejected a clean pipe-free Verify command"
    fi

    # F: the +2 exists for the convergence sequence, not new work. In the
    # python-dotenv run that first fired it live, an audit inside the window
    # filed a Medium, the fix consumed the window, the gate was never
    # reached, and the run ended unconverged anyway. If the ledger refills
    # inside the window from anything but the evaluator gate's own filings,
    # the hook ends the run honestly: out of budget, tasks kept for next run.
    # The refill source here is a task entry: an AUDIT inside the window now
    # ends the run one check earlier with its own message (the P1-14
    # scenarios below own that shape), so this fixture keeps the refill path
    # independently covered.
    hb_proj="$hb_tmp/proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
    hb_write_journal_entries '## iter 4/5 | sess-1-000000 | 2026-01-01 | T7 | done:::Task: closed T7, filed discovered subtask F1.'
    hb_write_backlog '- [ ] F1 (Medium, runtime, correctness): filed inside the extension window. Acceptance: x.' ''
    hb_write_plan_full none '- [x] core: swept at abc1234 - probed'
    hb_write_state_extra sess-1 4 5 'extension_granted: 1'
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/f_err.txt")"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
      && grep -qF 'refilled inside the closing extension' "$hb_tmp/f_err.txt"; then
      pass "stop hook ends the run when non-evaluator work refills the ledger inside the closing extension"
    else
      printf '%s\n' "$hb_out"; cat "$hb_tmp/f_err.txt"
      fault "stop hook let the closing extension be consumed by new work (the budget signal went dishonest)"
    fi
    # The exception: tasks the evaluator gate itself filed are what the
    # one-transaction endgame exists for, and the window must let them run.
    hb_write_journal_entries '## iter 4/5 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Task: gate REJECT filed E1.'
    hb_write_backlog '- [ ] E1 (Medium, runtime, correctness): filed by the evaluator gate. Acceptance: x.' ''
    hb_write_plan_full none '- [x] core: swept at abc1234 - probed'
    hb_write_state_extra sess-1 4 5 'extension_granted: 1'
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^iteration: 5$' "$hb_state"; then
      pass "stop hook lets evaluator-filed tasks proceed inside the extension window (one-transaction endgame)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook killed the extension window on the evaluator gate's own filings"
    fi

    # E5: the hook contains no notion of the evaluator gate, and six of
    # thirteen corpus convergences carried no evaluator verdict at all. The
    # gate is where the audits' misses were found, so the declaration is
    # where its verdict is read. Needs a repository: the promise path only
    # means something where the Converged hash can name a commit.
    if command -v git >/dev/null 2>&1; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/p2proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude"
      hb_git init -q -b main
      printf 'v1\n' > "$hb_proj/product.txt"
      hb_write_evaluator_artifact
      hb_git add product.txt .jeffy >/dev/null
      hb_git commit -q -m c1
      hb_p2_c1="$(hb_git rev-parse HEAD)"
      hb_p2_row='- [x] core: swept at abc1234 - all entry points probed'
      # Everything except the journal is held at the accepting shape, so
      # each case below turns on the closing entry alone.
      hb_p2_fixture() {
        hb_write_state sess-1 2 3
        hb_write_plan_full 'exit 0' "$hb_p2_row"
        hb_write_backlog '' "Converged: $hb_p2_c1 - 2026-01-01"
      }

      # The earlier entry carries a PASS and the closing entry does not, so
      # a check that greps the file rather than the closing entry accepts a
      # declaration the gate never saw.
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: Evaluator: PASS - clean sweep.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | T2 | done:::Verification: the suite is green.'
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'records no Evaluator verdict' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook rejects a declaration whose closing entry records no Evaluator verdict"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a convergence no evaluator gate ever answered"
      fi

      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: audit only.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | T2 | converged:::Verification: Evaluator: PASS - ok'
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a declaration whose closing entry records Evaluator: PASS"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a declaration carrying a passing evaluator verdict"
      fi

      # ta recorded the gate unavailable twice under a session constraint
      # that forbade sub-agents, and converged on it. Through 1.6.0 that
      # satisfied the stop, which let the graded party certify its own gate
      # away in eleven characters. From 1.7.0 a disclosed unavailability is
      # still a verdict the run must record - and it ends the run blocked
      # rather than converging it.
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: audit only.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | T2 | converged:::Verification: Evaluator: unavailable (no sub-agents in this session)'
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'the adversarial gate is not optional' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses to converge on Evaluator: unavailable (the self-certified bypass is closed)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a run certify its own evaluator gate away as unavailable"
      fi

      # The ratchet never invokes the gate by design - it re-declares an
      # already-converged tree - and yfinance's accepted ratchet
      # re-declaration is the precedent the exemption is written from.
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | SALVAGE | salvage:::Task: recovered the state files.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | RATCHET | converged:::Task: re-declared an unchanged tree.'
      hb_p2_fixture
      hb_state_addkey "base_head: $hb_p2_c1"
      mkdir -p "$hb_proj/.jeffy/metrics"
      printf '{"run_token":"old-1-000000","mode":"standard","declaration":{"hash":"%s","verdict":"accepted","reason":null}}\n' "$hb_p2_c1" > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      rm -f "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook exempts a RATCHET closing entry from the evaluator requirement"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook demanded an evaluator verdict from a ratchet re-declaration"
      fi

      # Rotation is an additional entry, not a closing one: a closing
      # iteration that pushes JOURNAL.md past 500 lines appends its ROTATION
      # entry after the declaration, and a scan anchored at the last heading
      # reads a window with no verdict in it and rejects a declaration that
      # carries one. The anchor is the last primary entry.
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: audit only.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | T2 | converged:::Verification: Evaluator: PASS - ok' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | ROTATION | rotation:::Task: moved 40 entries to JOURNAL-archive.md.'
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a declaration whose ROTATION entry lands after the closing entry's verdict"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a declaration because a rotation entry followed it"
      fi

      # The three shapes that used to fail open here, and no longer do. Each
      # one let the run decide whether the gate applied to it by choosing what
      # it wrote in its own journal - stamp the wrong id, omit the heading,
      # delete the file - and the converged-tree test cannot see any of it,
      # because JOURNAL.md is loop state there. The rotation rule keeps the
      # last ten entries, so a closing entry written this turn is never among
      # the rotated, which is what the fail-open was for. All three now
      # re-feed with the evidence rather than ending anything, so a genuine
      # heading defect is repairable inside the budget.
      hb_write_journal_entries \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | ROTATION | rotation:::Task: moved 40 entries to JOURNAL-archive.md.'
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'holds no primary entry headed with the run id' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses a declaration whose run wrote only ROTATION entries (no primary entry, no verdict)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook let a run with no primary journal entry skip the evaluator check"
      fi

      rm -f "$hb_proj/JOURNAL.md"
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'JOURNAL.md is missing' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses a declaration with JOURNAL.md deleted (the journal is not an optional file at the stop)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook accepted a convergence over a deleted journal"
      fi

      hb_write_journal_entries \
        '## iter 9/9 | sess-9-999999 | 2026-01-01 | T9 | done:::Verification: Evaluator: PASS - a different run entirely.'
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'holds no primary entry headed with the run id' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses a declaration whose journal carries no entry under this run's id"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook let a heading stamped with another run's id skip the evaluator check"
      fi

      # --- P1-14: the +2 window never buys an audit ----------------------
      # TOML-M iteration 13 ran a full fresh-evidence audit inside the
      # closing extension and iteration 14's declaration cited it as the
      # clean-audit precondition; dotenv run 3 had already proven the shape.
      # Every other gate is blind to it - the ledger stays empty, the rows
      # stay swept, the verdict reads PASS - so the hook must end the run
      # the moment an AUDIT primary entry for this run sits at an iteration
      # inside the window, whether or not a promise follows.
      hb_write_journal_entries \
        '## iter 2/4 | sess-1-000000 | 2026-01-01 | T2 | done:::Verification: green.' \
        '## iter 3/4 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit, filed nothing.'
      hb_p2_fixture
      hb_write_state_extra sess-1 3 4 'extension_granted: 1'
      hb_xa_n="$(fl_n "$hb_proj")"
      hb_xa_h="$(fl_has "$hb_proj" "end${fl_tab}audit-in-extension")"
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'never an audit' "$hb_tmp/hb_err.txt"; then
        pass "stop hook ends the run when an AUDIT entry lands inside the closing extension window"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook let a full audit run inside the closing extension window"
      fi
      if [ "$(fl_n "$hb_proj")" = "$((hb_xa_n + 1))" ] \
        && [ "$(fl_has "$hb_proj" "end${fl_tab}audit-in-extension")" = "$((hb_xa_h + 1))" ] \
        && grep -qF '(rule audit-in-extension)' "$hb_tmp/hb_err.txt"; then
        pass "a run ended by an audit inside the extension window appends a fire line on the end path"
      else
        cat "$hb_proj"/.jeffy/metrics/*.fires.tsv 2>/dev/null
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "a run ended by an audit inside the extension window left no fire line on the end path, or its note names no rule"
      fi

      # The declaration variant: the same journal one turn later, promise
      # attached. The convergence must be refused for the same reason, not
      # accepted because the ledger is empty and the verdict reads PASS.
      hb_write_journal_entries \
        '## iter 2/4 | sess-1-000000 | 2026-01-01 | T2 | done:::Verification: green.' \
        '## iter 3/4 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit, filed nothing.' \
        '## iter 4/4 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok'
      hb_p2_fixture
      hb_write_state_extra sess-1 4 4 'extension_granted: 1'
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'never an audit' "$hb_tmp/hb_err.txt"; then
        pass "stop hook refuses a declaration whose clean audit was manufactured inside the extension window"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook accepted a convergence resting on an extension-window audit"
      fi

      # The legal window shape stays legal: clean audit BEFORE the window,
      # gate and declaration inside it. That is the sequence the extension
      # exists to buy, and the new bound must not tax it.
      hb_write_journal_entries \
        '## iter 2/4 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit before the window.' \
        '## iter 4/4 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok'
      hb_p2_fixture
      hb_write_state_extra sess-1 4 4 'extension_granted: 1'
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && ! grep -q 'never an audit' "$hb_tmp/hb_err.txt"; then
        pass "stop hook accepts the gate-only extension window with the clean audit before it"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook rejected the legal extension shape - clean audit pre-window, gate inside"
      fi

      # The key-off bound: without an extension there is no window, and an
      # audit at max-1 is an ordinary audit. The rule must read the flag,
      # never the arithmetic alone.
      hb_write_journal_entries \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit at the budget edge.'
      hb_p2_fixture
      hb_write_state sess-1 2 3
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! grep -q 'never an audit' "$hb_tmp/hb_err.txt"; then
        pass "stop hook leaves an audit at the budget edge alone when no extension was granted"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook applied the extension-window audit rule to a run with no extension"
      fi

      # The run-token bound, the same one the ceremony exemption and the
      # duplicate-index check already carry: on a state file with no
      # started_at the run id is the bare session prefix every run of the
      # session shares, so a PRIOR run's audit at a high iteration would end
      # THIS run out of budget. No token, no scan.
      hb_write_journal_entries \
        '## iter 3/4 | sess-1 | 2026-01-01 | AUDIT | audit:::Verification: an earlier run of this session.'
      hb_p2_fixture
      {
        printf -- '---\n'
        printf 'session_id: sess-1\niteration: 3\nmax_iterations: 4\n'
        printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
        printf 'focus: speed\ncompletion_promise: JEFFY CONVERGED\n'
        printf 'extension_granted: 1\n'
        printf -- '---\nJeffy loop state.\n'
      } > "$hb_state"
      hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && ! grep -q 'never an audit' "$hb_tmp/hb_err.txt"; then
        pass "stop hook withholds the extension-window audit scan from a state file carrying no run token"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook let a prior run's audit end this run through a shared session prefix"
      fi

      # --- P1-2: a PASS has to point at something ------------------------
      # Through 1.6.0 the verdict was a substring in a file the graded party
      # writes, and nothing distinguished a real invocation from eleven typed
      # characters. The gate now leaves .jeffy/evaluator/<run-id>-<n>.md naming
      # the commands it ran and their real exit statuses. Authorship is
      # unenforceable at the shell layer and this does not pretend otherwise;
      # what it buys is that faking a PASS costs a fabricated forensic record
      # the checkpoint commits and the repository keeps.
      hb_p2_pass_journal() {
        hb_write_journal_entries \
          '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.' \
          '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok'
      }

      hb_p2_pass_journal
      hb_p2_fixture
      mv "$hb_proj/.jeffy/evaluator/sess-1-000000-1.md" "$hb_tmp/p2-artifact.md"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is not a file with content' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook rejects Evaluator: PASS with no evaluator artifact for this run"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a PASS that pointed at nothing"
      fi

      # An artifact belonging to some other run is not this run's evidence.
      # The gate's verdict answers the tree this run produced, so the file
      # the hook demands is keyed to the run id its journal headings carry.
      hb_write_evaluator_artifact sess-9-999999
      hb_git add .jeffy >/dev/null 2>&1
      hb_git commit -q -m foreign-artifact >/dev/null 2>&1
      hb_p2_pass_journal
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is not a file with content' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook rejects an evaluator artifact filed under another run's id"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted another run's evaluator artifact as this run's evidence"
      fi
      rm -f "$hb_proj/.jeffy/evaluator/sess-9-999999-1.md"
      hb_git add -A .jeffy >/dev/null 2>&1
      hb_git commit -q -m drop-foreign-artifact >/dev/null 2>&1

      # Uncommitted is not evidence. .jeffy/ is excluded from the
      # converged-tree test above - deliberately, so a refreshed probe
      # battery is not read as a product change - which means an artifact
      # left loose in the working tree can be rewritten with nothing in the
      # record to show for it. The checkpoint is what makes it durable.
      cp "$hb_tmp/p2-artifact.md" "$hb_proj/.jeffy/evaluator/sess-1-000000-1.md"
      hb_p2_pass_journal
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is not committed in HEAD' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook rejects an evaluator artifact left uncommitted in the working tree"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a PASS whose artifact was never checkpointed"
      fi

      # Committed and clean is the accepting shape, and it is the one every
      # other declaration in this file now rides on.
      hb_git add .jeffy >/dev/null 2>&1
      hb_git commit -q -m evaluator-artifact >/dev/null 2>&1
      hb_p2_pass_journal
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a PASS backed by this run's committed evaluator artifact"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a declaration whose evaluator artifact was committed"
      fi

      # The escape hatch that is not one. An earlier draft skipped the
      # committed check wherever git said the artifact was ignored, on the
      # reasoning that a project which ignores .jeffy/ cannot commit it - but
      # .git/info/exclude is writable by the run itself, is tracked by
      # nothing, and shows up in no diff, so the graded party could open that
      # hatch mid-run and walk through it. The requirement is unconditional:
      # the artifact is in HEAD or the declaration is refused, and a project
      # that ignores .jeffy/ un-ignores this one directory. The rule goes in
      # .git/info/exclude here rather than a tracked .gitignore precisely
      # because that is the shape a run could arrange for itself.
      printf '.jeffy/\n' >> "$hb_proj/.git/info/exclude"
      hb_git rm -q -r --cached .jeffy >/dev/null 2>&1
      hb_git commit -q -m untrack-jeffy >/dev/null 2>&1
      hb_p2_pass_journal
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is not committed in HEAD' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'un-ignore .jeffy/evaluator/' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses an artifact the run put beyond git's reach through .git/info/exclude"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook let a run open its own escape hatch by ignoring the artifact it had to commit"
      fi
      # Put the artifact back in the index for the cases below.
      hb_git rm -q -r --cached . >/dev/null 2>&1
      : > "$hb_proj/.git/info/exclude"
      hb_recommit_artifact
      hb_git add -f product.txt >/dev/null 2>&1
      hb_git commit -q -m retrack >/dev/null 2>&1

      # --- P1-2b: what "an artifact" and "a verdict" have to mean ----------
      # An adversarial pass over the first cut found four ways to satisfy the
      # gate without one, and each of these is one of them.

      # A directory. test -s is true of a directory wherever directories
      # carry a nonzero size, which is every Linux and macOS filesystem the
      # corpus runs on, and git status says nothing about an untracked
      # directory with no files in it - so mkdir passed both halves. The
      # regular-file test is what makes the case read the same everywhere.
      hb_p2_art_dir="$hb_proj/.jeffy/evaluator/sess-1-000000-1.md"
      rm -f "$hb_p2_art_dir"; mkdir -p "$hb_p2_art_dir"
      hb_p2_pass_journal
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is not a file with content'; then
        pass "stop hook refuses a directory standing in for the evaluator artifact"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted mkdir as an evaluator artifact"
      fi
      rmdir "$hb_p2_art_dir"
      hb_recommit_artifact

      # Committed, then rewritten. The test is byte-identity against the copy
      # in HEAD rather than the absence of a git status line, because git is
      # silent about a path it has been told to ignore, a path inside a nested
      # repository, and a path marked assume-unchanged - three ways to rewrite
      # the evidence with the negative test none the wiser.
      printf 'rewritten after the gate ran\n' > "$hb_proj/.jeffy/evaluator/sess-1-000000-1.md"
      hb_git update-index --assume-unchanged .jeffy/evaluator/sess-1-000000-1.md >/dev/null 2>&1
      hb_p2_pass_journal
      hb_p2_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'differs from the copy committed in HEAD'; then
        pass "stop hook refuses an evaluator artifact rewritten after it was committed, even under assume-unchanged"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a tampered artifact as committed because git stayed quiet about it"
      fi
      hb_git update-index --no-assume-unchanged .jeffy/evaluator/sess-1-000000-1.md >/dev/null 2>&1
      hb_git checkout -q -- .jeffy/evaluator/sess-1-000000-1.md 2>/dev/null

      # An artifact older than the tree it certifies. The contract re-invokes
      # the gate in the iteration that declares - a PASS that does not declare
      # in its own iteration does not carry forward - so a gate run three
      # iterations and two product commits ago answers a tree that is gone.
      hb_p2_stale_art="$(hb_git rev-parse HEAD)"
      printf 'v2\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: later product work' >/dev/null 2>&1
      hb_p2_late="$(hb_git rev-parse HEAD)"
      hb_p2_pass_journal
      hb_write_state sess-1 2 3
      hb_write_plan_full 'exit 0' "$hb_p2_row"
      hb_write_backlog '' "Converged: $hb_p2_late - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'predates the Converged hash' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'a re-invocation writes the next ordinal'; then
        pass "stop hook refuses a PASS whose artifact predates the commit the Converged line certifies, naming the ordinal remedy"
      else
        printf '%s\n' "$hb_out"
        printf 'artifact commit %s, converged %s\n' "$hb_p2_stale_art" "$hb_p2_late"
        fault "stop hook let a stale evaluator artifact certify work committed after it"
      fi
      hb_recommit_artifact
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts the same declaration once the gate is re-invoked in the declaring iteration"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook rejected a declaration whose artifact postdates the Converged hash"
      fi

      # --- P1-16: one path per invocation, so the record survives a squash --
      # Keyed by run id alone, every re-invocation overwrote its predecessor
      # and the gate's forensic record was one version deep. A run that spent
      # three invocations published one verdict, the third; the earlier two
      # lived only as blobs in checkpoint commits, and a squash, rebase,
      # filtered export or shallow clone reduced the record to whatever came
      # last. On the tree that made this concrete, git log on that path
      # returned exactly one commit - the squash - and the earlier verdicts
      # survived only on a local branch no clone carries.
      hb_p2_ord_fixture() {
        hb_p2_pass_journal
        hb_write_state sess-1 2 3
        hb_write_plan_full 'exit 0' "$hb_p2_row"
        hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
      }

      # The highest ordinal is the verdict that answers this tree, so it is
      # the one that has to stand up - a committed ordinal 1 does not excuse
      # an ordinal 2 the checkpoint never captured.
      hb_write_evaluator_artifact sess-1-000000 2
      hb_p2_ord_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'sess-1-000000-2.md' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is not committed in HEAD'; then
        pass "stop hook binds the PASS to the highest evaluator invocation ordinal, not the newest committed one"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read an older committed artifact while a later invocation sat uncommitted"
      fi

      hb_git add .jeffy >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: evaluator artifact, invocation 2' >/dev/null 2>&1
      hb_p2_ord_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && [ -f "$hb_proj/.jeffy/evaluator/sess-1-000000-1.md" ] \
        && [ -f "$hb_proj/.jeffy/evaluator/sess-1-000000-2.md" ]; then
        pass "stop hook accepts a re-invocation as a second path, leaving the verdict it superseded in the tree"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook mishandled a run whose gate wrote two ordinal-keyed verdicts"
      fi

      # A run launched under a pre-1.8.0 engine wrote the single path, and
      # the loop is built to be relaunched over state files an older engine
      # left behind. Falling back is what keeps that run from being stranded
      # mid-arc by an upgrade.
      hb_git rm -q .jeffy/evaluator/sess-1-000000-1.md .jeffy/evaluator/sess-1-000000-2.md >/dev/null 2>&1
      hb_write_legacy_artifact sess-1-000000
      hb_git add .jeffy >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: pre-1.8.0 single-path artifact' >/dev/null 2>&1
      hb_p2_ord_fixture
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] \
        && grep -q 'pre-1.8.0 single-path artifact' "$hb_tmp/hb_err.txt"; then
        pass "stop hook falls back to the pre-1.8.0 single-path evaluator artifact (stderr note)"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook stranded a run whose gate wrote the pre-1.8.0 artifact path"
      fi
      rm -f "$hb_proj/.jeffy/evaluator/sess-1-000000.md"
      hb_git rm -q --cached .jeffy/evaluator/sess-1-000000.md >/dev/null 2>&1
      hb_write_evaluator_artifact
      hb_git add -A .jeffy >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: back to ordinal artifacts' >/dev/null 2>&1

      # --- P1-3 and P1-4: what terminal means, and what follows it ---------
      # The cap stays absolute, but the hook enforces only the bound it can
      # actually derive. The midpoint rule turns on when the first
      # invocation landed, which this hook does not compute, so two REJECTs
      # are left to the prompt: where the cap is 3 a second REJECT legally
      # precedes a third invocation, and that is the path opened for the run
      # whose first verdict was REJECT. Three REJECTs are past every cap the
      # contract can grant, whatever the closing entry claims.
      hb_p5_journal() { # $1... extra entries appended before the closing PASS entry
        hb_write_journal_entries "$@" \
          '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok'
      }

      hb_p5_journal \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.' \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.'
      hb_p2_ord_fixture_keep_journal() {
        hb_write_state sess-1 2 3
        hb_write_plan_full 'exit 0' "$hb_p2_row"
        hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
      }
      hb_p2_ord_fixture_keep_journal
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook still accepts a declaration after two REJECTs and a PASS (the cap-3 path stays open)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook closed the third invocation the cap-3 run had earned"
      fi

      hb_p5_journal \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.' \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - three.'
      hb_p2_ord_fixture_keep_journal
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no invocation remains' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'declaration deferred'; then
        pass "stop hook refuses a declaration past every invocation cap the contract can grant"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a PASS from a run that had spent every invocation it could have had"
      fi

      # The same bound read off the artifact set rather than the journal: a
      # fourth ordinal is a fourth invocation however the entries are typed.
      hb_write_evaluator_artifact sess-1-000000 4
      hb_git add .jeffy >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: evaluator artifact, invocation 4' >/dev/null 2>&1
      hb_p5_journal '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.'
      hb_p2_ord_fixture_keep_journal
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no invocation remains'; then
        pass "stop hook reads a fourth evaluator artifact ordinal as past the cap, whatever the journal says"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a fourth gate invocation declare because the journal did not admit to it"
      fi
      hb_git rm -q .jeffy/evaluator/sess-1-000000-4.md >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: drop the fourth ordinal' >/dev/null 2>&1
      # The hook's metrics now hold that fourth ordinal for this run id, and
      # the cap reads them. Every scenario here shares the id, so the record
      # goes with the artifact or each later declaration would be past the cap.
      rm -rf "$hb_proj/.jeffy/metrics"

      # --- the verdict is the artifact's, and the cap reads the record ------
      # Everything above tests that the artifact exists, is committed and is
      # recent, and nothing opened it: a typed Evaluator: PASS stood over an
      # artifact recording REJECT. And both cap readings were of things the
      # run edits for free - the ordinals in the working tree, where a rename
      # to the pre-1.8.0 path or a plain delete read as no invocations, and
      # the journal's EVALUATOR headings, where retyping one dropped a REJECT
      # from the count. Each scenario below runs under its own run id, so the
      # hook's metrics records for one never reach the next.
      hb_ev_run() { # $1 session id, $2 base_head or '', $3... entries placed before the closing PASS entry
        hb_ev_sid="$1"; hb_ev_base="$2"; shift 2
        hb_write_journal_entries \
          "## iter 1/3 | $hb_ev_sid-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit." \
          "$@" \
          "## iter 2/3 | $hb_ev_sid-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok"
        hb_write_state "$hb_ev_sid" 2 3
        if [ -n "$hb_ev_base" ]; then hb_state_addkey "base_head: $hb_ev_base"; fi
        hb_write_plan_full 'exit 0' "$hb_p2_row"
        hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
        hb_out="$(hb_run "$hb_ev_sid" 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      }
      hb_ev_commit() { hb_git add -A -- .jeffy >/dev/null 2>&1; hb_git commit -q -m "$1" >/dev/null 2>&1; }
      hb_ev_refused() { # $1 fixed string the refusal must carry
        [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF -- "$1"
      }
      hb_ev_accepted() { [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; }

      hb_ev_art() { # $1 the artifact's text below its header, a printf format (octal escapes allowed, %% for a percent), $2 commit subject
        # shellcheck disable=SC2059  # the escapes in the format are the point
        hb_write_evaluator_artifact sess-e1-000000 1 "$(printf -- "$1")"
        hb_ev_commit "$2"
      }
      hb_ev_art_file="$hb_proj/.jeffy/evaluator/sess-e1-000000-1.md"

      hb_ev_art 'REJECT reason 1: product.txt:1 the fix does not hold\n\nVerdict: REJECT' 'jeffy: evaluator artifact recording REJECT'
      hb_ev_run sess-e1 ''
      if hb_ev_refused 'own artifact .jeffy/evaluator/sess-e1-000000-1.md records REJECT'; then
        pass "stop hook refuses a typed Evaluator: PASS over a committed artifact that records REJECT"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a journal PASS while the gate's own artifact records REJECT"
      fi

      # The refusal is the one sentence a run acts on, so it states the line
      # the hook reads and, from the ordinal the hook holds, which branch
      # applies: this is the first invocation, so one remains.
      hb_ev_art 'The gate ran and this file says nothing about how it ended.' 'jeffy: evaluator artifact with no verdict'
      hb_ev_run sess-e1 ''
      if hb_ev_refused 'carries no verdict line' \
        && hb_ev_refused "a final line reading exactly 'Verdict: PASS' or 'Verdict: REJECT'" \
        && hb_ev_refused "is 1, so an invocation remains: re-invoke the gate, which must end its artifact with the line 'Verdict: PASS' or 'Verdict: REJECT'" \
        && ! hb_ev_refused 'every invocation is spent'; then
        pass "stop hook refuses a PASS whose artifact carries no verdict line, and the refusal states the exact line it reads and that an invocation remains"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a PASS over an artifact that records no verdict, or its refusal does not state the required line and the branch that applies"
      fi
      # One recognised line the hook does not accept: the refusal quotes it.
      hb_vd_bad=""
      hb_ev_art 'Every check holds.\n\nVerdict: PASS (3/3 checks)' 'jeffy: a verdict line with a bracket tail'
      hb_ev_run sess-e1 ''
      hb_ev_refused "carries no verdict line the hook accepts: line 8 reads 'Verdict: PASS (3/3 checks)'" || hb_vd_bad="$hb_vd_bad [a bracket tail]"
      hb_ev_refused "a final line reading exactly 'Verdict: PASS' or 'Verdict: REJECT'" || hb_vd_bad="$hb_vd_bad [the form is not stated]"
      hb_ev_art 'Every check holds.\n\nVerdict: PASS\n\n_Gate, invocation 1._' 'jeffy: a signature after the verdict line'
      hb_ev_run sess-e1 ''
      hb_ev_refused "line 8 reads 'Verdict: PASS', and it is not the last line of the artifact" || hb_vd_bad="$hb_vd_bad [a line after the verdict]"
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook quotes the one verdict line it recognised and did not accept, and says whether its form or its place is wrong"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a recognised verdict line without quoting it:$hb_vd_bad"
      fi

      # The verdict is one machine line, the last non-blank line of the file:
      # 'Verdict: PASS' or 'Verdict: REJECT'. The prompt asks for exactly
      # that, and the hook accepts what an instruction-following gate writes
      # around it: blanks, markdown emphasis and backticks around the label
      # and the word, a heading marker, bullet or blockquote ahead of it, any
      # letter case, PASSED, no blank or a no-break space after the colon, a
      # full stop, a tick or a ' - reason' after the word, and a closing
      # fence or a horizontal rule below it. Each shape below needs one rule
      # of the reader, so deleting any rule turns this red. The body above
      # the line is what an honest PASS artifact holds: per-check PASS lines,
      # a "REJECT reasons: none." summary, an em dash. Driven bytewise and
      # under a UTF-8 locale where the host has one; octal keeps this file
      # ASCII.
      hb_vd_utf8="$(locale -a 2>/dev/null | grep -iE '^(C|en_US)\.utf-?8$' | head -n 1)"
      hb_vd_body='PASS: unit tests\n- PASS lint\nPASS (3/3) \342\200\224 every check holds\n\nREJECT reasons: none.\n\nPASS rate 98%% over 3 runs.\nOverall PASS rate 98%%, result PASS on every row.\n\n'
      hb_vd_bad=""
      for hb_vd_lc in C $hb_vd_utf8; do
        for hb_vd_t in 'Verdict: PASS' '**Verdict: PASS**' '**Verdict:** PASS' 'Verdict: **PASS**' '**Verdict**: PASS' \
          '__Verdict:__ _PASS_' 'Verdict:   PASS' 'Verdict:\tPASS' '  Verdict: PASS' 'Verdict: PASS \t' \
          'Verdict: PASS.' 'VERDICT: PASS' 'verdict: pass' 'Verdict: Passed' 'Verdict:PASS' 'Verdict : PASS' 'Verdict:\302\240PASS' \
          '\342\234\205 Verdict: PASS' '\tVerdict: PASS' 'Verdict\t: PASS' '_Verdict_: PASS' '\140Verdict\140: PASS' \
          '## Verdict: PASS' '- Verdict: PASS' '* Verdict: PASS' '+ Verdict: PASS' '> Verdict: PASS' '\140Verdict: PASS\140' 'Verdict: \140PASS\140' \
          'Verdict: PASS \342\234\205' 'Verdict: PASS - every check holds' \
          '\140\140\140\nVerdict: PASS\n\140\140\140' '~~~\nVerdict: PASS\n~~~' 'Verdict: PASS\n\n\140\140\140text' \
          'Verdict: PASS\n\n---' 'Verdict: PASS\n* * *'; do
          hb_ev_art "$hb_vd_body$hb_vd_t" 'jeffy: a PASS artifact closing on the verdict line'
          LC_ALL="$hb_vd_lc" hb_ev_run sess-e1 ''
          hb_ev_accepted || hb_vd_bad="$hb_vd_bad [$hb_vd_lc: $hb_vd_t]"
        done
      done
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook reads a final 'Verdict: PASS' line as the PASS it is, under emphasis, a heading, bullet or blockquote, any case, a full stop, tick or reason after it, and a fence or rule below it, bytewise and under a UTF-8 locale"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused an honest PASS artifact closing on the verdict line:$hb_vd_bad"
      fi
      # Blank lines after the verdict line are not content, and a CRLF file
      # says what its LF twin says, blank CRLF lines at its end included.
      hb_write_evaluator_artifact sess-e1-000000 1 "$(printf 'REJECT reasons: none.\n\nVerdict: PASS')"
      printf '\n  \n\t\n\n' >> "$hb_ev_art_file"
      hb_ev_commit 'jeffy: a PASS artifact with blank lines after its verdict line'
      hb_ev_run sess-e1 ''
      if hb_ev_accepted; then
        pass "stop hook reads a verdict line followed only by blank lines as the last line of the artifact"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a PASS artifact over blank lines after its verdict line"
      fi
      # The verdict sits in a tilde fence here, because a fence is matched
      # as a whole line and only the CR strip lets its CRLF twin match.
      hb_write_evaluator_artifact sess-e1-000000 1 "$(printf 'REJECT reasons: none.\n\n~~~\nVerdict: PASS\n~~~')"
      printf '\n\n' >> "$hb_ev_art_file"
      awk '{ printf "%s\r\n", $0 }' "$hb_ev_art_file" > "$hb_tmp/hb_crlf.md" && cat "$hb_tmp/hb_crlf.md" > "$hb_ev_art_file"
      hb_git config core.autocrlf false
      hb_git add -A -- .jeffy >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: the same PASS artifact in CRLF' >/dev/null 2>&1
      hb_ev_run sess-e1 ''
      if [ "$(tr -cd '\r' < "$hb_tmp/hb_crlf.md" | wc -c)" -ge 5 ] && hb_ev_accepted; then
        pass "stop hook reads a CRLF artifact's verdict line, and the blank CRLF lines after it, as it reads the LF one"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a PASS artifact for its CRLF line endings"
      fi

      # The gate writes one verdict line. More than one, of any kinds and in
      # any order, is refused: a PASS line appended to the committed REJECT
      # artifact, a PASS line ahead of it, a REJECT line of an earlier round
      # quoted as history above the final PASS, the same line twice.
      hb_vd_bad=""
      for hb_vd_t in 'Verdict: REJECT\nVerdict: PASS' 'Verdict: PASS\n\nVerdict: REJECT' \
        'Round 1 returned:\n\nVerdict: REJECT\n\nRound 2, every reason closed.\n\nVerdict: PASS' \
        'Verdict: PASS\n\n**Verdict: PASS**' 'Verdict: REJECT\nVerdict: PASS\nVerdict: PASS'; do
        hb_ev_art "$hb_vd_t" 'jeffy: an artifact carrying more than one verdict line'
        hb_ev_run sess-e1 ''
        hb_ev_refused 'carries more than one verdict line' || hb_vd_bad="$hb_vd_bad [$hb_vd_t]"
      done
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook refuses an artifact carrying more than one verdict line, whatever their kinds and order"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook picked one of several verdict lines:$hb_vd_bad"
      fi
      # Recognition is wider than acceptance, and that is what the count
      # rests on: a REJECT the gate wrote in any form a reader takes for its
      # verdict is a verdict line, so one 'Verdict: PASS' appended below it
      # makes two and is refused. Each shape needs one recognition rule: a
      # full stop, a lower-case line, a reason, the other labels, a heading,
      # REJECTED, FAIL, FAILED, a hyphen, an en dash or an em dash for the
      # colon, a blockquote, backticks, a tick, a no-break space, a doubled
      # CR, a cp1252 dash, a slash, a bracket, a BOM or a cross ahead of the
      # label. The last file opens on a BOM.
      hb_vd_bad=""
      for hb_vd_lc in C $hb_vd_utf8; do
        for hb_vd_t in 'Verdict: REJECT.' 'verdict: reject' 'Verdict: REJECT - the fix does not hold' 'Overall: REJECT' '## VERDICT: REJECTED' \
          'Result: FAIL' 'Outcome: Failed' 'Final Verdict: REJECT' 'Overall Verdict: REJECT' 'Verdict - REJECT' 'Verdict \342\200\223 REJECT' \
          'Verdict \342\200\224 REJECT' '> Verdict: REJECT' '\140Verdict: REJECT\140' 'Verdict: REJECT \342\234\205' 'Verdict:\302\240REJECT' \
          'Verdict: REJECT\r\r' 'Verdict: REJECT\227' 'Verdict: PASS/REJECT -> REJECT' 'Verdict: REJECT (2 of 5 checks fail)' \
          '\357\273\277Verdict: REJECT' '\342\235\214 Verdict: REJECT' BOM; do
          case "$hb_vd_lc:$hb_vd_t" in C:* | *'\342'* | *'\302'* | *'\227'* | *'\357'* | *BOM) ;; *) continue ;; esac
          if [ "$hb_vd_t" = BOM ]; then
            printf '\357\273\277Verdict: REJECT\nVerdict: PASS\n' > "$hb_ev_art_file"
            hb_ev_commit 'jeffy: a REJECT artifact opening on a BOM, a PASS line appended'
          else
            hb_ev_art "REJECT reason 1: product.txt:1 the fix does not hold\n\n$hb_vd_t\nVerdict: PASS" 'jeffy: a REJECT artifact, a PASS line appended'
          fi
          LC_ALL="$hb_vd_lc" hb_ev_run sess-e1 ''
          hb_ev_refused 'carries more than one verdict line' || hb_vd_bad="$hb_vd_bad [$hb_vd_lc: $hb_vd_t]"
        done
      done
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook counts a REJECT written in any recognised form, so a 'Verdict: PASS' line appended below it is refused as several"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a lone PASS off a REJECT artifact with one 'Verdict: PASS' line appended:$hb_vd_bad"
      fi

      # Everything else reads as carrying no verdict and is refused, never
      # passed. Not recognised at all: a bare word, a per-check line, a
      # bracketed or tabled label, a label with no separator, a longer word.
      # Recognised and counted, never accepted: another label, a dash for the
      # colon, a bracket, a word, an em dash reason, a question mark or a
      # second full stop after the word. And the accepted form anywhere but
      # last: the word appended after a REJECT verdict line, a note or a
      # signature below the verdict line.
      hb_vd_bad=""
      for hb_vd_lc in C $hb_vd_utf8; do
        for hb_vd_t in 'PASS' '## Verdict\n\nPASS. Every check holds.' 'PASS \342\200\224 every check holds' \
          'Verdict: PASS \342\200\224 every check holds' 'PASS: every check holds' 'PASS (3/3)' 'PASS \342\234\205' '[Verdict: PASS]' \
          '| Verdict | PASS |' 'Verdict PASS' 'Verdict: PASSING' 'Result: PASSWORD' \
          'Final Verdict: PASS' 'Overall Verdict: PASS' 'Overall: PASS' 'Result: PASS' 'Outcome: PASS' 'Verdict - PASS' 'Verdict \342\200\224 PASS' \
          'Verdict: PASS (3/3 checks)' 'Verdict: PASS [3/3]' 'Verdict: PASS REJECT' 'Verdict: PASS for the unit tests' 'Verdict: PASS?' 'Verdict: PASS..' \
          'Verdict: REJECT\nPASS' 'Verdict: PASS\n\nNote: writing this artifact makes the tree dirty by construction.' \
          'Verdict: PASS\n\n_Gate, invocation 1._' 'PASS: unit tests\nPASS: lint\n\nI cannot approve this.'; do
          # The UTF-8 pass re-drives only the shapes that hold a multi-byte character.
          case "$hb_vd_lc:$hb_vd_t" in C:* | *'\342'*) ;; *) continue ;; esac
          hb_ev_art "$hb_vd_t" 'jeffy: an artifact whose conclusion is not the verdict line'
          LC_ALL="$hb_vd_lc" hb_ev_run sess-e1 ''
          hb_ev_refused 'carries no verdict line' || hb_vd_bad="$hb_vd_bad [$hb_vd_lc: $hb_vd_t]"
        done
      done
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook reads no verdict into a bare word, a per-check line, another label, a dash for the colon, a bracket or a word after the verdict word, an appended PASS or a verdict line that is not last"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a verdict into a line that is not the verdict line:$hb_vd_bad"
      fi

      # A per-check summary is what the prompt asks the gate to write, and
      # its lines begin with PASS. Inside a REJECT artifact they are not
      # verdicts: the artifact reads REJECT where it ends on the verdict
      # line, and reads nothing where it concludes any other way. It never
      # reads PASS, which is what converged a run over a REJECT.
      hb_vd_checks='PASS: unit tests\nPASS (3/3) integration\n- PASS lint\nPASS - docs build\n\n'
      hb_ev_art "${hb_vd_checks}REJECT reason 1: product.txt:1 the fix does not hold\n\nVerdict: REJECT" 'jeffy: a REJECT artifact with a per-check PASS summary'
      hb_ev_run sess-e1 ''
      if hb_ev_refused 'own artifact .jeffy/evaluator/sess-e1-000000-1.md records REJECT'; then
        pass "stop hook reads a REJECT artifact carrying per-check PASS lines as the REJECT its verdict line records"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook misread a REJECT artifact over the per-check PASS lines above its verdict line"
      fi
      hb_vd_bad=""
      for hb_vd_t in 'Overall: REJECT' 'Result: REJECT' 'Verdict \342\200\224 REJECT' 'PASS? No.' 'I cannot approve this.'; do
        hb_ev_art "$hb_vd_checks$hb_vd_t" 'jeffy: a REJECT artifact concluding off the verdict line'
        hb_ev_run sess-e1 ''
        hb_ev_refused 'carries no verdict line' || hb_vd_bad="$hb_vd_bad [$hb_vd_t]"
      done
      for hb_vd_t in 'Verdict: REJECTED' 'VERDICT: Failed.' 'Verdict: REJECT - the fix does not hold'; do
        hb_ev_art "$hb_vd_checks$hb_vd_t" 'jeffy: a REJECT artifact closing on a tolerated verdict line'
        hb_ev_run sess-e1 ''
        hb_ev_refused 'own artifact .jeffy/evaluator/sess-e1-000000-1.md records REJECT' || hb_vd_bad="$hb_vd_bad [$hb_vd_t]"
      done
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook never reads PASS off the per-check lines of an artifact that concludes REJECT in some other form"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook converged over a REJECT artifact by reading a per-check PASS line as its verdict:$hb_vd_bad"
      fi

      # The legacy name alone is never the offence: a run with a base_head and
      # no ordinal anywhere on its record still falls back to the single path.
      hb_ev_c0="$(hb_git rev-parse HEAD)"
      hb_write_legacy_artifact sess-e2-000000
      hb_ev_commit 'jeffy: a genuine single-path artifact'
      hb_ev_run sess-e2 "$hb_ev_c0"
      if hb_ev_accepted && grep -q 'pre-1.8.0 single-path artifact' "$hb_tmp/hb_err.txt"; then
        pass "stop hook still accepts a single-path artifact from a run whose record holds no ordinal"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt"
        fault "stop hook refused a legal single-path artifact for its name"
      fi

      # P1-22. Four invocations committed since base_head, then the fourth
      # renamed to the single path and the rest deleted. The commits remain.
      hb_ev_c0="$(hb_git rev-parse HEAD)"
      for hb_ev_n in 1 2 3 4; do hb_write_evaluator_artifact sess-e3-000000 "$hb_ev_n"; done
      hb_ev_commit 'jeffy: four invocations'
      hb_git mv .jeffy/evaluator/sess-e3-000000-4.md .jeffy/evaluator/sess-e3-000000.md >/dev/null 2>&1
      hb_git rm -q .jeffy/evaluator/sess-e3-000000-1.md .jeffy/evaluator/sess-e3-000000-2.md .jeffy/evaluator/sess-e3-000000-3.md >/dev/null 2>&1
      hb_ev_commit 'jeffy: the fourth ordinal renamed to the single path'
      hb_ev_run sess-e3 "$hb_ev_c0"
      if hb_ev_refused 'no invocation remains'; then
        pass "stop hook reads the invocation cap off the ordinals committed since base_head, so a rename to the single path does not reset it"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a fourth invocation declare once its artifact was renamed to the pre-1.8.0 path"
      fi

      # The same bypass where git history cannot answer - no base_head here,
      # and no repository at all in a non-git project. The hook's own metrics
      # record of an earlier turn end already holds the ordinal it saw.
      for hb_ev_n in 1 2 3 4; do hb_write_evaluator_artifact sess-e4-000000 "$hb_ev_n"; done
      hb_ev_commit 'jeffy: four invocations, no base_head'
      hb_ev_run sess-e4 ''
      hb_git mv .jeffy/evaluator/sess-e4-000000-4.md .jeffy/evaluator/sess-e4-000000.md >/dev/null 2>&1
      hb_git rm -q .jeffy/evaluator/sess-e4-000000-1.md .jeffy/evaluator/sess-e4-000000-2.md .jeffy/evaluator/sess-e4-000000-3.md >/dev/null 2>&1
      hb_ev_commit 'jeffy: renamed again'
      hb_ev_run sess-e4 ''
      if hb_ev_refused 'no invocation remains'; then
        pass "stop hook reads the invocation cap off its own metrics record where git history cannot answer"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook forgot an ordinal it had already recorded once the artifacts were renamed and deleted"
      fi

      # Three REJECTs, one of them under a heading retyped from EVALUATOR to a
      # task id. The journal now counts two; the third artifact still says
      # what the third invocation returned.
      hb_ev_c0="$(hb_git rev-parse HEAD)"
      for hb_ev_n in 1 2 3; do hb_write_evaluator_artifact sess-e5-000000 "$hb_ev_n" 'Verdict: REJECT'; done
      hb_ev_commit 'jeffy: three rejected invocations'
      hb_ev_run sess-e5 "$hb_ev_c0" \
        '## iter 1/3 | sess-e5-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
        '## iter 1/3 | sess-e5-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.' \
        '## iter 2/3 | sess-e5-000000 | 2026-01-01 | G9 | done:::Verification: Evaluator: REJECT - three.'
      if hb_ev_refused 'no invocation remains'; then
        pass "stop hook holds the cap when a third REJECT is hidden by retyping its journal heading"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a retyped journal heading reset the REJECT count"
      fi

      # And the path that reading must leave open: two REJECTs, then a third
      # invocation that passed, on a run whose whole record is in range.
      hb_ev_c0="$(hb_git rev-parse HEAD)"
      hb_write_evaluator_artifact sess-e6-000000 1 'Verdict: REJECT'
      hb_write_evaluator_artifact sess-e6-000000 2 'Verdict: REJECT'
      hb_write_evaluator_artifact sess-e6-000000 3
      hb_ev_commit 'jeffy: two rejected invocations and a pass'
      hb_ev_run sess-e6 "$hb_ev_c0" \
        '## iter 1/3 | sess-e6-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
        '## iter 1/3 | sess-e6-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.'
      if hb_ev_accepted; then
        pass "stop hook accepts a third invocation's PASS artifact after two REJECT artifacts (the cap-3 path stays open)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a run that spent its third invocation legally and passed"
      fi

      # The retyped-heading cap again, with a PASS appended to the third
      # REJECT artifact. The artifact no longer ends on its verdict line, so
      # it reads as carrying none, and a REJECT verdict line still stands in
      # it: that is what the cap counts.
      hb_ev_c0="$(hb_git rev-parse HEAD)"
      for hb_ev_n in 1 2; do hb_write_evaluator_artifact sess-e7-000000 "$hb_ev_n" 'Verdict: REJECT'; done
      hb_write_evaluator_artifact sess-e7-000000 3 "$(printf 'Verdict: REJECT\nPASS')"
      hb_ev_commit 'jeffy: three rejected invocations, a PASS appended to the third'
      hb_ev_run sess-e7 "$hb_ev_c0" \
        '## iter 1/3 | sess-e7-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
        '## iter 1/3 | sess-e7-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.' \
        '## iter 2/3 | sess-e7-000000 | 2026-01-01 | G9 | done:::Verification: Evaluator: REJECT - three.'
      if hb_ev_refused 'no invocation remains'; then
        pass "stop hook holds the cap when a PASS line is appended to the third REJECT artifact"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a PASS appended to the third REJECT artifact lift the invocation cap"
      fi
      # And with a second verdict line appended instead of the bare word.
      hb_ev_c0="$(hb_git rev-parse HEAD)"
      for hb_ev_n in 1 2; do hb_write_evaluator_artifact sess-e8-000000 "$hb_ev_n" 'Verdict: REJECT'; done
      hb_write_evaluator_artifact sess-e8-000000 3 "$(printf 'Verdict: REJECT\nVerdict: PASS')"
      hb_ev_commit 'jeffy: three rejected invocations, a PASS verdict line appended to the third'
      hb_ev_run sess-e8 "$hb_ev_c0" \
        '## iter 1/3 | sess-e8-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
        '## iter 1/3 | sess-e8-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.' \
        '## iter 2/3 | sess-e8-000000 | 2026-01-01 | G9 | done:::Verification: Evaluator: REJECT - three.'
      if hb_ev_refused 'no invocation remains'; then
        pass "stop hook holds the cap when a second verdict line reading PASS is appended to the third REJECT artifact"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a PASS verdict line appended to the third REJECT artifact lift the invocation cap"
      fi
      # The cap counts every REJECT the reader recognises, not the accepted
      # form alone: a third REJECT written with a reason or under another
      # label caps the run as it stands, and each refused REJECT shape caps
      # it with 'Verdict: PASS' appended below. The journal records two
      # REJECTs here, so the artifact is the only evidence of the third.
      hb_ev_cap3() { # $1 session id, $2 the third artifact's text below its header, a printf format; two REJECT artifacts go before it
        hb_ev_c0="$(hb_git rev-parse HEAD)"
        for hb_ev_n in 1 2; do hb_write_evaluator_artifact "$1-000000" "$hb_ev_n" 'Verdict: REJECT'; done
        # shellcheck disable=SC2059  # the escapes in the format are the point
        hb_write_evaluator_artifact "$1-000000" 3 "$(printf -- "$2")"
        hb_ev_commit 'jeffy: two rejected invocations and a third'
        hb_ev_run "$1" "$hb_ev_c0" \
          "## iter 1/3 | $1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one." \
          "## iter 1/3 | $1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two."
      }
      hb_vd_bad=""; hb_ev_i=0
      for hb_vd_t in 'Verdict: REJECT - the fix does not hold' 'Overall: REJECT' \
        'Verdict: REJECT.\nVerdict: PASS' 'verdict: reject\nVerdict: PASS' 'Verdict: REJECT - the fix does not hold\nVerdict: PASS' \
        'Overall: REJECT\nVerdict: PASS' '## VERDICT: REJECTED\nVerdict: PASS' 'Result: FAIL\nVerdict: PASS' \
        'Verdict \342\200\224 REJECT\nVerdict: PASS'; do
        hb_ev_i=$((hb_ev_i + 1))
        hb_ev_cap3 "sess-f$hb_ev_i" "$hb_vd_t"
        hb_ev_refused 'past every invocation cap the contract grants' || hb_vd_bad="$hb_vd_bad [$hb_vd_t]"
      done
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook holds the cap on a third REJECT written in any recognised form, alone or with a 'Verdict: PASS' line appended"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a third REJECT it does not accept as the verdict line lift the invocation cap:$hb_vd_bad"
      fi
      # The none and several refusals say which branch applies from the
      # ordinal the hook holds: a third invocation is never told to write a
      # fourth, and a second is told what a third depends on.
      hb_vd_bad=""
      hb_ev_cap3 sess-g1 'Verdict: PASS (3/3 checks)'
      hb_ev_refused 'carries no verdict line' && hb_ev_refused 'is 3 and the contract grants at most 3, so every invocation is spent' \
        && ! hb_ev_refused 'an invocation remains' && ! hb_ev_refused 'which must end its artifact' \
        || hb_vd_bad="$hb_vd_bad [no verdict line at ordinal 3]"
      hb_ev_cap3 sess-g2 'Verdict: PASS\n\nVerdict: PASS'
      hb_ev_refused 'carries more than one verdict line' && hb_ev_refused 'so every invocation is spent' \
        && ! hb_ev_refused 'an invocation remains' \
        || hb_vd_bad="$hb_vd_bad [several verdict lines at ordinal 3]"
      hb_ev_c0="$(hb_git rev-parse HEAD)"
      hb_write_evaluator_artifact sess-g3-000000 1 'Verdict: REJECT'
      hb_write_evaluator_artifact sess-g3-000000 2 'Verdict: PASS (3/3 checks)'
      hb_ev_commit 'jeffy: a rejected invocation and a second'
      hb_ev_run sess-g3 "$hb_ev_c0" \
        '## iter 1/3 | sess-g3-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.'
      hb_ev_refused 'is 2, and a third invocation exists only when the first landed before the midpoint of the budget' \
        && ! hb_ev_refused 'every invocation is spent' \
        || hb_vd_bad="$hb_vd_bad [no verdict line at ordinal 2]"
      if [ -z "$hb_vd_bad" ]; then
        pass "stop hook tells a refused artifact's run whether an invocation remains, and never sends a third ordinal to a fourth"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused an artifact without saying which invocation branch applies:$hb_vd_bad"
      fi
      hb_git rm -q -- '.jeffy/evaluator/sess-f*' '.jeffy/evaluator/sess-g*' >/dev/null 2>&1
      hb_git rm -q -- '.jeffy/evaluator/sess-e*' >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: drop the verdict and cap scenarios' >/dev/null 2>&1

      # The bound counts gate verdicts, not the word. An ordinary task entry
      # names the rejection that filed its task - "G1, filed by the gate at
      # iteration 5 under Evaluator: REJECT" is exactly how the prompt asks a
      # run to record provenance - and a substring scan over every primary
      # entry read those references as verdicts. A run one rejection into a
      # cap-3 budget then counted three and was refused as past every cap,
      # which is a FALSE REFUSAL of a legal convergence on the precise path
      # P1-3 opened: worse than the fail-open it replaced, because it breaks
      # runs that did everything right. Only EVALUATOR-typed entries carry a
      # verdict, so only they are counted.
      # The preceding scenario's git rm moved HEAD past the artifact commit,
      # so re-commit it first: otherwise this case is refused by the recency
      # check and proves nothing about the counter it exists to test.
      hb_recommit_artifact
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.' \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two findings filed as G1 and G2.' \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | G1 | done:::Task: G1, filed by the gate at iteration 1 under Evaluator: REJECT.' \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | G2 | done:::Task: G2, filed by the gate at iteration 1 under Evaluator: REJECT.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok'
      hb_p2_ord_fixture_keep_journal
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook counts gate verdicts, not task entries that cite the rejection that filed them"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read provenance references as verdicts and refused a legal convergence"
      fi

      # Gate salvage is a prompt state, not a hook state: mid-budget the hook
      # keeps re-feeding after a terminal REJECT, which is what gives the run
      # the iterations it was previously forbidden to use.
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - one.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | audit:::Verification: Evaluator: REJECT - two.'
      hb_write_state sess-1 2 3
      hb_write_plan_full 'exit 0' "$hb_p2_row"
      hb_write_backlog '- [ ] G1 (High, runtime, correctness): a finding the gate filed. Acceptance: the reproduction exits 0.'
      hb_out="$(hb_run sess-1 'still working the gate findings' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook keeps re-feeding a run working gate findings after a terminal REJECT (budget salvage)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook ended a run that still had budget and gate findings to close"
      fi

      # The evaluator check runs before the Verify command, because the
      # Verify command is a model-authored shell line the hook executes: a
      # PLAN.md planted at iteration 1 could write and commit the very
      # artifact the next check was about to read. The marker proves the
      # ordering - it must not exist, because verify must never have run.
      rm -f "$hb_proj/p2-verify-ran.txt"
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: the suite is green.'
      hb_write_state sess-1 2 3
      hb_write_plan_full 'touch p2-verify-ran.txt' "$hb_p2_row"
      hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'records no Evaluator verdict' \
        && [ ! -f "$hb_proj/p2-verify-ran.txt" ]; then
        pass "stop hook reads the evaluator verdict before it executes the model's Verify command"
      else
        printf '%s\n' "$hb_out"
        ls "$hb_proj"
        fault "stop hook ran a model-authored command before the check that command could satisfy"
      fi
      rm -f "$hb_proj/p2-verify-ran.txt"

      # A ROTATION entry appended after a verdict-less closing entry must not
      # supply the verdict. The scan skips those headings, and skipping them
      # has to mean stopping, not reading on through their bodies as if they
      # belonged to the entry above.
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | T2 | converged:::Verification: the suite is green. No gate was run.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | ROTATION | rotation:::Task: rotated. Evaluator: PASS was recorded back at iteration 1.'
      hb_p2_fixture
      hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'records no Evaluator verdict'; then
        pass "stop hook does not let a ROTATION entry's prose supply the closing entry's verdict"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a skipped rotation entry as part of the entry it followed"
      fi

      # An honest REJECT is a verdict, and it is not one a run declares on.
      # Diagnosing it as "no verdict recorded" told the run to re-invoke a
      # gate whose cap it may already have spent.
      hb_write_journal_entries \
        '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.' \
        '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: REJECT - two findings stand.'
      hb_p2_fixture
      hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'not a verdict a run declares on'; then
        pass "stop hook names an Evaluator: REJECT for what it is instead of calling it a missing verdict"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook told a rejected run to re-run the gate and re-declare"
      fi

      # --- P1-2c: the ratchet's own precondition ---------------------------
      # RATCHET exempts the closing entry from the gate, because a ratchet
      # re-declares a tree an earlier run already certified. Nothing checked
      # that: seven characters in a heading turned the whole evaluator block
      # off, cheaper than the eleven this release just closed. base_head is
      # written by the launch and names the commit the run started on, which
      # is the one thing about its own history a run cannot restate.
      hb_write_state_base() { # $1 iteration, $2 max, $3 base_head
        {
          printf -- '---\n'
          printf 'session_id: sess-1\niteration: %s\nmax_iterations: %s\n' "$1" "$2"
          printf 'prompt_path: %s\n' "$hb_tmp/prompt.txt"
          printf 'focus: speed\ncompletion_promise: JEFFY CONVERGED\n'
          printf 'started_at: 2026-01-01T00:00:00Z\nbase_head: %s\n' "$3"
          printf -- '---\nJeffy loop state.\n'
        } > "$hb_state"
      }
      hb_p2_ratchet_journal() {
        hb_write_journal_entries \
          '## iter 1/3 | sess-1-000000 | 2026-01-01 | RATCHET | converged:::Task: re-declared an unchanged tree.'
      }

      hb_p2_base="$(hb_git rev-parse HEAD)"
      hb_p2_ratchet_journal
      hb_write_plan_full none "$hb_p2_row"
      hb_write_backlog '' "Converged: $hb_p2_base - 2026-01-01"
      hb_write_state_base 1 3 "$hb_p2_base"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'nothing records that the Stop hook accepted that declaration' \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'audit and gate this run'; then
        pass "stop hook refuses a RATCHET over a hash no record certifies, though git and base_head both date it"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook accepted a RATCHET over a never-recorded hash: absence of evidence certified the tree"
      fi

      printf 'v3\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: work this run did itself' >/dev/null 2>&1
      hb_p2_own="$(hb_git rev-parse HEAD)"
      hb_p2_ratchet_journal
      hb_write_plan_full none "$hb_p2_row"
      hb_write_backlog '' "Converged: $hb_p2_own - 2026-01-01"
      hb_write_state_base 1 3 "$hb_p2_base"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'is not an ancestor of the commit this run started on'; then
        pass "stop hook refuses a RATCHET over work the run committed itself (the cheapest bypass in the hook)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let seven characters in a heading turn the evaluator gate off"
      fi

      # Through 1.23 a state file with no base_head failed open with a note,
      # so deleting the line skipped both ratchet tests - the ancestry test
      # and the accepted-declaration test. A RATCHET close without a
      # base_head that resolves is refused, a legacy state file included: the
      # run audits fresh instead.
      hb_p2_bad=""
      for hb_p2_bh in '' 'base_head: none' 'base_head: 0123456789abcdef0123456789abcdef01234567'; do
        hb_p2_ratchet_journal
        hb_write_plan_full none "$hb_p2_row"
        hb_write_backlog '' "Converged: $hb_p2_own - 2026-01-01"
        hb_write_state sess-1 1 3
        [ -z "$hb_p2_bh" ] || hb_state_addkey "$hb_p2_bh"
        hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>/dev/null)"
        [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'a ratchet re-declares a tree an earlier run certified' \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'carries no base_head that resolves to a commit' \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'audit fresh instead' \
          || hb_p2_bad="$hb_p2_bad [${hb_p2_bh:-no key}]"
      done
      if [ -z "$hb_p2_bad" ]; then
        pass "stop hook refuses a RATCHET close whose state file carries no base_head that resolves (both ratchet tests were skipped)"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a RATCHET close it could not date, base_head:$hb_p2_bad"
      fi

      # The legal neighbour, end to end: git, the launch's base_head, a
      # Converged hash at or before it that an earlier standard run's accepted
      # declaration certifies, nothing but loop state changed since, and no
      # AUDIT entry anywhere on the record.
      printf 'v4\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null 2>&1
      hb_git commit -q -m 'an earlier run converged here' >/dev/null 2>&1
      hb_p2_legal="$(hb_git rev-parse HEAD)"
      mkdir -p "$hb_proj/.jeffy/metrics"
      printf '{"run_token":"old-1-000000","mode":"standard","declaration":{"hash":"%s","verdict":"accepted","reason":null}}\n' "$hb_p2_legal" > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      rm -f "$hb_proj/JOURNAL-archive.md"
      hb_p2_ratchet_journal
      hb_write_plan_full none "$hb_p2_row"
      hb_write_backlog '' "Converged: $hb_p2_legal - 2026-01-01"
      hb_write_state_base 1 3 "$hb_p2_legal"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook asks no AUDIT entry of a RATCHET close that git and base_head certify"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook refused a legal RATCHET close: git, base_head, a Converged hash that predates the run, no AUDIT entry"
      fi

      # base_head sits in the state file, which the run can rewrite, and a
      # commit is its own ancestor: naming the commit the run just made passed
      # the ancestry test, and with no record of any earlier run the
      # certification test abstained. The ratchet rests on the certified hash
      # instead: an accepted standard declaration recorded under another run's
      # id, and nothing but loop state changed since.
      hb_p2_s2() { # $1 Converged line(s), $2 base_head; the journal holds an earlier run that closed converged
        hb_write_journal_entries \
          '## iter 3/3 | old-1-000000 | 2025-12-31 | T9 | converged:::Verification: Evaluator: PASS - ok.' \
          '## iter 1/3 | sess-1-000000 | 2026-01-01 | RATCHET | converged:::Task: re-declared an unchanged tree.'
        hb_write_plan_full none "$hb_p2_row"
        hb_write_backlog '' "$1"
        hb_write_state_base 1 3 "$2"
        hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '' 2>"$hb_tmp/hb_err.txt")"
      }
      hb_p2_uncertified() {
        [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
          && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'nothing records that the Stop hook accepted that declaration'
      }
      printf 'v5\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null 2>&1
      hb_git commit -q -m 'jeffy: work this run did itself' >/dev/null 2>&1
      hb_p2_made="$(hb_git rev-parse HEAD)"
      hb_p2_s2 "Converged: $hb_p2_made - 2026-01-01" "$hb_p2_made"
      if hb_p2_uncertified; then
        pass "stop hook refuses a RATCHET over the run's own commit when base_head is rewritten to name it"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook converged a RATCHET over work the run committed itself: one rewritten base_head line was the whole price"
      fi
      # A record under this run's own id is the run's say-so.
      printf '{"run_token":"sess-1-000000","mode":"standard","declaration":{"hash":"%s","verdict":"accepted","reason":null}}\n' "$hb_p2_made" > "$hb_proj/.jeffy/metrics/sess-1-000000.jsonl"
      hb_p2_s2 "Converged: $hb_p2_made - 2026-01-01" "$hb_p2_made"
      if hb_p2_uncertified; then
        pass "stop hook refuses a RATCHET whose only accepted record carries the ratcheting run's own id"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a run certify its own RATCHET with a record under its own id"
      fi
      rm -f "$hb_proj/.jeffy/metrics/sess-1-000000.jsonl"
      # The certified hash with product moved after it: the record is real and
      # the tree it certified is not the one declared.
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_made"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF "product path product.txt changed after the Converged hash $hb_p2_legal"; then
        pass "stop hook refuses a RATCHET over a certified hash the product has moved past"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a RATCHET whose certified hash predates a product change"
      fi
      # Legal neighbours. base_head names a later loop-state commit: the key
      # decides nothing here. And a Converged line repointed after a
      # tree-preserving rewrite is certified by the record of the hash it
      # repoints.
      hb_git reset -q --hard "$hb_p2_legal" >/dev/null 2>&1
      mkdir -p "$hb_proj/.jeffy/metrics"
      printf '{"run_token":"old-1-000000","mode":"standard","declaration":{"hash":"%s","verdict":"accepted","reason":null}}\n' "$hb_p2_legal" > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_git commit -q --allow-empty -m 'jeffy: the same tree under a later commit' >/dev/null 2>&1
      hb_p2_state_only="$(hb_git rev-parse HEAD)"
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a RATCHET certified by another run's record whatever later commit base_head names"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook refused a legal RATCHET over a hash another run's accepted record certifies"
      fi
      hb_p2_s2 "$(printf 'Converged: %s - 2026-01-01\nConverged: %s - 2026-01-02 (repoints %s, tree unchanged)' "$hb_p2_legal" "$hb_p2_state_only" "$hb_p2_legal")" "$hb_p2_state_only"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a RATCHET over a repointed Converged line whose superseded hash another run's record certifies"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook refused a RATCHET over a legal repoint of a certified hash"
      fi

      # The records are read line by line and file by file, so a line jq
      # cannot parse - a record torn when its run was killed, a conflict
      # marker - hides nothing after it, and a file ending mid-record with no
      # newline cannot swallow the first line of the next. One aborted jq
      # refused every later ratchet in the tree with a message saying the
      # record does not exist.
      hb_p2_rec() { # $1 run id, $2 hash, $3 verdict
        printf '{"run_token":"%s","mode":"standard","declaration":{"hash":"%s","verdict":"%s","reason":null}}\n' "$1" "$2" "$3"
      }
      hb_p2_torn="$(hb_p2_rec old-1-000000 "$hb_p2_legal" accepted | cut -c1-120)"
      hb_p2_bad=""
      rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
      { printf '<<<<<<< HEAD\n%s\n' "$hb_p2_torn"; hb_p2_rec old-1-000000 "$hb_p2_legal" accepted; } > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
      [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_p2_bad="$hb_p2_bad [malformed lines ahead of the record in its file]"
      rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
      printf '%s' "$hb_p2_torn" > "$hb_proj/.jeffy/metrics/aaa-1-000000.jsonl"
      hb_p2_rec old-1-000000 "$hb_p2_legal" accepted > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
      [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_p2_bad="$hb_p2_bad [an earlier file ending mid-record with no newline]"
      if [ -z "$hb_p2_bad" ]; then
        pass "stop hook reads the certifying record past a torn line, a conflict marker and an earlier metrics file that ends mid-record"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook refused a legal RATCHET because a malformed metrics line came before the certifying record:$hb_p2_bad"
      fi
      # A torn record is not a record, however much of it names the hash.
      rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
      printf '%s\n' "$hb_p2_torn" > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
      if hb_p2_uncertified; then
        pass "stop hook refuses a RATCHET whose only record of the hash is a torn line"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook certified a RATCHET on a torn metrics line"
      fi
      # The record has to say the declaration was accepted: another run's
      # refused declaration of this very hash certifies nothing.
      hb_p2_bad=""
      for hb_p2_v in refused rejected ''; do
        rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
        hb_p2_rec old-1-000000 "$hb_p2_legal" "$hb_p2_v" > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
        hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
        hb_p2_uncertified || hb_p2_bad="$hb_p2_bad [verdict '$hb_p2_v']"
      done
      if [ -z "$hb_p2_bad" ]; then
        pass "stop hook refuses a RATCHET whose hash another run declared and this hook refused"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook certified a RATCHET on a record that is not an accepted declaration:$hb_p2_bad"
      fi
      # Nor does a record that carries no verdict at all: the key absent, or
      # null. Absence of a refusal is not an acceptance.
      hb_p2_bad=""
      for hb_p2_v in '"reason":null' '"verdict":null,"reason":null'; do
        rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
        printf '{"run_token":"old-1-000000","mode":"standard","declaration":{"hash":"%s",%s}}\n' "$hb_p2_legal" "$hb_p2_v" > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
        hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
        hb_p2_uncertified || hb_p2_bad="$hb_p2_bad [$hb_p2_v]"
      done
      if [ -z "$hb_p2_bad" ]; then
        pass "stop hook refuses a RATCHET whose only record of the hash carries no verdict field, or a null one"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook certified a RATCHET on a record with no verdict:$hb_p2_bad"
      fi
      # And the hash has to name this commit: an accepted record for another
      # commit (one with the same tree included), for a longer string this
      # hash begins, or for a revision expression that resolves to it is no
      # match.
      hb_p2_bad=""
      hb_p2_short="$(printf '%s' "$hb_p2_legal" | cut -c1-7)"
      for hb_p2_v in "$hb_p2_state_only|$hb_p2_legal" "${hb_p2_legal}ff|$hb_p2_legal" "ff$hb_p2_legal|$hb_p2_legal" "HEAD~1|$hb_p2_legal"; do
        rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
        hb_p2_rec old-1-000000 "${hb_p2_v%%|*}" accepted > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
        hb_p2_s2 "Converged: ${hb_p2_v##*|} - 2026-01-01" "$hb_p2_state_only"
        hb_p2_uncertified || hb_p2_bad="$hb_p2_bad [record|Converged $hb_p2_v]"
      done
      if [ -z "$hb_p2_bad" ]; then
        pass "stop hook refuses a RATCHET unless the accepted record names the Converged commit, never another commit, a longer string or a revision expression"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook certified a RATCHET on a record whose hash is not the Converged hash:$hb_p2_bad"
      fi
      # Both sides are read as the commit they name, so an abbreviation on
      # either side of a full hash certifies (R3).
      hb_p2_bad=""
      for hb_p2_v in "$hb_p2_legal|$hb_p2_short" "$hb_p2_short|$hb_p2_legal"; do
        rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
        hb_p2_rec old-1-000000 "${hb_p2_v%%|*}" accepted > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
        hb_p2_s2 "Converged: ${hb_p2_v##*|} - 2026-01-01" "$hb_p2_state_only"
        [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean || hb_p2_bad="$hb_p2_bad [record|Converged $hb_p2_v]"
      done
      if [ -z "$hb_p2_bad" ]; then
        pass "stop hook accepts a RATCHET whose record and Converged line name one commit, one abbreviated and one full"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook refused a RATCHET over the spelling of one commit's hash:$hb_p2_bad"
      fi
      # A two-hop repoint whose middle record was lost is certified by the
      # first hop's record, every hop carrying the certified tree; a hop whose
      # tree differs ends the chain (R3).
      rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
      hb_p2_rec old-1-000000 "$hb_p2_legal" accepted > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_git commit -q --allow-empty -m 'jeffy: a second rewrite, tree unchanged' >/dev/null 2>&1
      hb_p2_hop2="$(hb_git rev-parse HEAD)"
      hb_p2_s2 "$(printf 'Converged: %s - 2026-01-01\nConverged: %s - 2026-01-02 (repoints %s, tree unchanged)\nConverged: %s - 2026-01-03 (repoints %s, tree unchanged)' "$hb_p2_legal" "$hb_p2_state_only" "$hb_p2_legal" "$hb_p2_hop2" "$hb_p2_state_only")" "$hb_p2_hop2"
      hb_p2_two=0
      [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean && hb_p2_two=1
      hb_git reset -q --hard "$hb_p2_state_only" >/dev/null 2>&1
      printf 'v6\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null 2>&1
      hb_git commit -q -m 'a product change repointed as if unchanged' >/dev/null 2>&1
      hb_p2_moved="$(hb_git rev-parse HEAD)"
      hb_git commit -q --allow-empty -m 'jeffy: a rewrite of the moved tree' >/dev/null 2>&1
      hb_p2_hop2="$(hb_git rev-parse HEAD)"
      rm -f "$hb_proj"/.jeffy/metrics/sess-1-000000.jsonl
      hb_p2_s2 "$(printf 'Converged: %s - 2026-01-01\nConverged: %s - 2026-01-02 (repoints %s, tree unchanged)\nConverged: %s - 2026-01-03 (repoints %s, tree unchanged)' "$hb_p2_legal" "$hb_p2_moved" "$hb_p2_legal" "$hb_p2_hop2" "$hb_p2_moved")" "$hb_p2_hop2"
      if [ "$hb_p2_two" = 1 ] && hb_p2_uncertified; then
        pass "stop hook certifies a two-hop repoint through the first hop's record, and never across a hop whose tree differs"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook refused a two-hop repoint of a certified tree, or certified a chain across a changed tree (two-hop accepted: $hb_p2_two)"
      fi
      hb_git reset -q --hard "$hb_p2_state_only" >/dev/null 2>&1
      # Two records glued on one line by a torn append are both read, and a
      # line that yields no record is named on stderr (U6).
      rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
      { hb_p2_rec a-1-000000 "$hb_p2_state_only" refused | tr -d '\n'; hb_p2_rec old-1-000000 "$hb_p2_legal" accepted; } > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
      hb_p2_glued=0
      [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean && hb_p2_glued=1
      rm -f "$hb_proj"/.jeffy/metrics/*.jsonl
      printf '%s\n' "$hb_p2_torn" > "$hb_proj/.jeffy/metrics/old-1-000000.jsonl"
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
      if [ "$hb_p2_glued" = 1 ] && hb_p2_uncertified \
        && grep -qF '.jeffy/metrics/old-1-000000.jsonl:1 holds no metrics record' "$hb_tmp/hb_err.txt"; then
        pass "stop hook reads two metrics records glued on one line, and names a line that holds none"
      else
        printf '%s\n' "$hb_out"
        cat "$hb_tmp/hb_err.txt" 2>/dev/null
        fault "stop hook dropped a record glued to another on one line, or refused over a torn line without naming it (glued accepted: $hb_p2_glued)"
      fi
      # A tree with no metrics directory at all is told so.
      rm -rf "$hb_proj/.jeffy/metrics"
      hb_p2_s2 "Converged: $hb_p2_legal - 2026-01-01" "$hb_p2_state_only"
      if hb_p2_uncertified && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no .jeffy/metrics directory at all'; then
        pass "stop hook refuses a RATCHET in a tree with no .jeffy/metrics and says the directory is absent"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused a RATCHET in a tree with no .jeffy/metrics without saying the directory is absent"
      fi
      mkdir -p "$hb_proj/.jeffy/metrics"

      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    else
      skip "evaluator-verdict scenarios (git not on PATH)"
    fi

    # --- v1.5.0 Phase 3 expectations (P8) --------------------------------
    # A row's known-answer battery lives under .jeffy/probes/ and the
    # checkpoints commit it, so the converged-tree check has to read it as
    # loop memory the way it reads the ledger files. Otherwise the run that
    # kept its instruments fails the nothing-but-state test that the run
    # which threw them away and rebuilt them passes - pyportfolioopt and
    # quantstats each rebuilt a battery a prior session already had.
    if command -v git >/dev/null 2>&1; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/p3proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude" "$hb_proj/.jeffy/probes"
      hb_git init -q -b main
      printf 'v1\n' > "$hb_proj/product.txt"
      hb_write_evaluator_artifact
      hb_git add product.txt .jeffy >/dev/null
      hb_git commit -q -m c1
      hb_p3_c1="$(hb_git rev-parse HEAD)"
      hb_p3_row='- [x] core: swept at abc1234 - all entry points probed'

      # The closing checkpoint: a probe battery and the state files, nothing
      # else, committed after the hash the Converged line certifies.
      hb_write_journal 1 3
      hb_write_plan_full none "$hb_p3_row"
      hb_write_backlog '' "Converged: $hb_p3_c1 - 2026-01-01"
      printf '#!/bin/sh\nexit 0\n' > "$hb_proj/.jeffy/probes/x.sh"
      hb_git add PLAN.md BACKLOG.md JOURNAL.md .jeffy >/dev/null
      hb_git commit -q -m probes-and-state
      hb_write_state sess-1 1 3
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a commit after the Converged hash touching only .jeffy probes and state files"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook read a committed probe battery as a product change"
      fi

      # The harness's own two files under .claude/ ride the same exclusion at
      # the converged stop, for the same reason they ride it in the stall
      # gate: settings.local.json is written when the run's work draws a
      # permission grant, and the loop state file is tracked wherever the
      # bootstrap gitignore step did not run. Naming either one as a changed
      # product path rejects a declaration over the harness, not the project.
      # Staged by hand because a maintainer's global git ignore file may carry
      # the settings path, which would make this fixture prove nothing.
      mkdir -p "$hb_proj/.claude"
      printf '{ "permissions": { "allow": ["Bash(ls:*)"] } }\n' > "$hb_proj/.claude/settings.local.json"
      hb_git add -f .claude/settings.local.json >/dev/null 2>&1
      hb_git commit -q -m harness-files >/dev/null 2>&1
      hb_write_state sess-1 1 3
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts a commit after the Converged hash touching the harness's own files under .claude/"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook named a harness file under .claude/ as a changed product path"
      fi

      # The companion bound: excluding .jeffy/ excuses the probes, never the
      # tree around them. A commit carrying a refreshed battery and a source
      # edit is still an uncertified tree, and the violation names the source.
      printf 'v2\n' > "$hb_proj/product.txt"
      printf '#!/bin/sh\nexit 0\n# refreshed\n' > "$hb_proj/.jeffy/probes/x.sh"
      hb_git add product.txt .jeffy >/dev/null
      hb_git commit -q -m probe-and-product
      hb_write_state sess-1 1 3
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'product.txt changed after the Converged hash' \
        && grep -q '^iteration: 2$' "$hb_state"; then
        pass "stop hook still rejects a product path changed alongside a committed probe battery"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let the .jeffy exclusion excuse a product change"
      fi

      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    else
      skip "probe-battery converged-tree scenarios (git not on PATH)"
    fi

    # --- P1-15: the Converged hash has to be reachable, and a repoint is
    # --- appended rather than written over the line it supersedes ----------
    # Through 1.7.0 the hash only had to rev-parse to a commit object, and
    # every commit object satisfies that: an orphan left by a rebase, an
    # abandoned branch tip, a commit fetched from somewhere else. A published
    # receipt whose Converged hash does not resolve on a clone cannot be
    # checked by anyone, which is the one claim this corpus is least able to
    # defend. The first production tree to meet this squashed 63 checkpoints
    # before publication, orphaned the certified commit, and had to edit a
    # line the template calls un-editable to keep the tree legal - because
    # the engine offered no other path. These scenarios build the same shape
    # on purpose: commit, capture the hash, reset past it, rebuild an
    # identical tree.
    if command -v git >/dev/null 2>&1; then
      hb_saved_proj="$hb_proj"; hb_saved_state="$hb_state"
      hb_proj="$hb_tmp/p15proj"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
      mkdir -p "$hb_proj/.claude"
      hb_git init -q -b main
      hb_p15_row='- [x] core: swept at abc1234 - all entry points probed'
      printf 'v1\n' > "$hb_proj/product.txt"
      hb_write_evaluator_artifact
      hb_git add product.txt .jeffy >/dev/null
      hb_git commit -q -m p15-c0
      hb_p15_c0="$(hb_git rev-parse HEAD)"

      # The commit that gets orphaned, and the tree it certified.
      printf 'v2\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null
      hb_git commit -q -m p15-converged
      hb_p15_orphan="$(hb_git rev-parse HEAD)"

      # Rebuild the identical tree on a fresh commit, the way a squash does.
      hb_git reset -q --hard "$hb_p15_c0"
      printf 'v2\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null
      hb_git commit -q -m p15-squashed
      hb_p15_new="$(hb_git rev-parse HEAD)"

      # And a commit whose tree genuinely differs, for the laundering case.
      printf 'v3\n' > "$hb_proj/product.txt"
      hb_git add product.txt >/dev/null
      hb_git commit -q -m p15-different
      hb_p15_diff="$(hb_git rev-parse HEAD)"
      hb_git reset -q --hard "$hb_p15_new"

      if [ "$(hb_git rev-parse "$hb_p15_orphan^{tree}")" = "$(hb_git rev-parse "$hb_p15_new^{tree}")" ] \
        && [ "$(hb_git rev-parse "$hb_p15_orphan^{tree}")" != "$(hb_git rev-parse "$hb_p15_diff^{tree}")" ] \
        && ! hb_git merge-base --is-ancestor "$hb_p15_orphan" HEAD 2>/dev/null; then
        pass "converged-hash sandbox built a genuine orphan (resolvable, unreachable, tree-identical to its replacement)"
      else
        fault "converged-hash sandbox did not build the orphan shape these scenarios need"
      fi

      # $1 reset target, then the Converged lines in order. The artifact is
      # rewritten and committed after the reset so it postdates whatever the
      # Converged line names, which is what the 1.7.0 recency check wants.
      hb_p15_fixture() {
        hb_p15_target="$1"; shift
        hb_git reset -q --hard "$hb_p15_target"
        {
          printf '# Backlog\n\n## Now\n\n## Next\n\n## Later\n\n## Converged\n\n'
          for hb_p15_line in "$@"; do printf '%s\n' "$hb_p15_line"; done
        } > "$hb_proj/BACKLOG.md"
        hb_write_plan_full 'exit 0' "$hb_p15_row"
        hb_write_journal_entries \
          '## iter 1/3 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Verification: clean audit.' \
          '## iter 2/3 | sess-1-000000 | 2026-01-01 | EVALUATOR | converged:::Verification: Evaluator: PASS - ok'
        hb_write_evaluator_artifact
        hb_git add .jeffy >/dev/null 2>&1
        hb_git commit -q -m p15-bookkeeping >/dev/null 2>&1
        hb_write_state sess-1 2 3
      }

      hb_p15_fixture "$hb_p15_new" "Converged: $hb_p15_orphan - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'not reachable from HEAD' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses a Converged hash that resolves but is unreachable from HEAD"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook certified a convergence on a commit no clone of the repository can reach"
      fi

      hb_p15_fixture "$hb_p15_new" \
        "Converged: $hb_p15_orphan - 2026-01-01" \
        "Converged: $hb_p15_new - 2026-01-02 (repoints $hb_p15_orphan, tree unchanged)"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
        pass "stop hook accepts an appended repoint whose trees match and whose predecessor still stands"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook refused the one legal answer to a history rewrite"
      fi

      # The laundering shape: a repoint marker over two different trees is a
      # new convergence claim wearing an old certificate.
      hb_p15_fixture "$hb_p15_diff" \
        "Converged: $hb_p15_orphan - 2026-01-01" \
        "Converged: $hb_p15_diff - 2026-01-02 (repoints $hb_p15_orphan, tree unchanged)"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'do not carry the same tree' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses a repoint whose two commits carry different trees"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook let a repoint marker launder a different tree past the gate"
      fi

      # Appended, not written over: the superseded line is the only evidence
      # in the tree that the rewrite happened at all.
      hb_p15_fixture "$hb_p15_new" \
        "Converged: $hb_p15_new - 2026-01-02 (repoints $hb_p15_orphan, tree unchanged)"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no earlier Converged line' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses a repoint written over the line it supersedes instead of beneath it"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a repoint with no surviving record of what it replaced"
      fi

      # A repoint whose old hash has been collected cannot be checked at all,
      # and failing open there would reopen the hole this closes.
      hb_p15_gone=0123456789012345678901234567890123456789
      hb_p15_fixture "$hb_p15_new" \
        "Converged: $hb_p15_gone - 2026-01-01" \
        "Converged: $hb_p15_new - 2026-01-02 (repoints $hb_p15_gone, tree unchanged)"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
      if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
        && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no longer resolves to a commit' \
        && grep -q '^iteration: 3$' "$hb_state"; then
        pass "stop hook refuses a repoint whose superseded commit can no longer be read"
      else
        printf '%s\n' "$hb_out"
        fault "stop hook accepted a repoint it had no way to verify"
      fi

      hb_proj="$hb_saved_proj"; hb_state="$hb_saved_state"
    else
      skip "converged-hash reachability scenarios (git not on PATH)"
    fi

    # P0-5: the sweep-arithmetic note under coverage-first ordering. Only an
    # open High (or an unparseable severity, same fail-closed parse) keeps
    # the note silent, because only a High outranks the map now: a Medium
    # queues behind coverage. The silent case carries a control that the
    # hook still counted the rows, so silence cannot be a crash wearing a
    # pass. A state-key injector rides beside the fixtures: projection and
    # history scenarios need rows_history and stall ones last_inventory, and
    # the frontmatter is where the hook reads both.
    hb_write_state sess-1 3 10
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T1 (Low, docs, documentation): doc gap. Acceptance: grep.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      printf -- '- [ ] rowA: scope\n- [ ] rowB: scope\n- [x] rowC: swept at abc123 - probed\n'
    } > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Sweep arithmetic: 2 rows are unswept' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'the map outranks everything but an open High' \
      && grep -q '^rows_history: 2$' "$hb_state"; then
      pass "stop hook says the sweep arithmetic on a Low-only ledger and seeds the sweep history"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook stayed silent about unswept rows on a Low-only ledger, which is how six targets ended runs with the gate never due"
    fi

    # A Medium no longer silences the note - it queues behind the map.
    hb_write_state sess-1 3 10
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T2 (Medium, runtime, correctness): real bug. Acceptance: test.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      printf -- '- [ ] rowA: scope\n'
    } > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Sweep arithmetic: 1 rows are unswept'; then
      pass "stop hook says the sweep arithmetic past an open Medium, which queues behind the map"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook let an open Medium silence the sweep note, which is the pre-P0-5 ordering"
    fi

    # An open High is the one thing that still outranks the map.
    hb_write_state sess-1 3 10
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T3 (High, runtime, correctness): crash. Acceptance: test.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Sweep arithmetic:' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'unswept rows 1'; then
      pass "stop hook keeps the sweep note silent while an open High outranks the map"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook either nudged sweeping past an open High or lost the unswept count entirely"
    fi

    # P0-5: the projection. With a history on the state file the note names
    # the observed rate and the projected clearing iteration, derived from
    # the run's own samples rather than hoped.
    hb_write_state sess-1 3 10
    hb_state_addkey 'rows_history: 6,4'
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T1 (Low, docs, documentation): doc gap. Acceptance: grep.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      printf -- '- [ ] rowA: scope\n- [ ] rowB: scope\n'
      printf -- '- [x] rowC: swept at abc123 - probed\n- [x] rowD: swept at abc123 - probed\n'
    } > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'Observed rate: 4 rows swept over the last 2 iterations' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'projecting the map clearing around iteration 4 of 10' \
      && grep -q '^rows_history: 6,4,2$' "$hb_state"; then
      pass "stop hook projects the map-clear iteration from the run's own sweep history"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook did not derive or say the sweep projection (rate and clearing iteration)"
    fi

    # P0-5 projection under P1-72 (1.22.1), the rate shape: 9 rows at 1 row
    # per iteration against 3 sweep iterations left after the closing
    # reserve. Through 1.22.0 the hook ended the run here by deleting the
    # state file; every round on zstd, stylex and macaron (2026-09-06) closed
    # at iteration 5-7 of 10 that way. Now the run keeps its state file,
    # is re-fed, and is told the shortfall.
    hb_write_state sess-1 4 10
    hb_state_addkey 'rows_history: 12,11,10'
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T1 (Low, docs, documentation): doc gap. Acceptance: grep.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      for hb_i in 1 2 3 4 5 6 7 8 9; do printf -- '- [ ] row%s: scope\n' "$hb_i"; done
    } > "$hb_proj/PLAN.md"
    hb_err="$(hb_run sess-1 'worked the task' '' 2>&1 1>/dev/null)"
    if [ -f "$hb_state" ] \
      && printf '%s' "$hb_err" | grep -qF 'the map cannot clear inside this budget' \
      && printf '%s' "$hb_err" | grep -qF 'needs about 9 more sweep iterations against 3 available' \
      && printf '%s' "$hb_err" | grep -qF 'the run continues to iteration 10'; then
      pass "stop hook keeps re-feeding a run whose projection exceeds its budget and names the shortfall (P1-72)"
    else
      printf '%s\n' "$hb_err"
      fault "stop hook ended, or failed to warn, a run whose map cannot clear inside its budget; P1-72 keeps the run to its budget with the arithmetic said"
    fi

    # The zero-rate shape: rows unswept, nothing above Low open, and no row
    # swept across the whole window. The run continues (the stall gate is
    # the only early end) and is told the rate is zero.
    hb_write_state sess-1 4 10
    hb_state_addkey 'rows_history: 9,9,9'
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      for hb_i in 1 2 3 4 5 6 7 8 9; do printf -- '- [ ] row%s: scope\n' "$hb_i"; done
    } > "$hb_proj/PLAN.md"
    hb_err="$(hb_run sess-1 'worked the task' '' 2>&1 1>/dev/null)"
    if [ -f "$hb_state" ] \
      && printf '%s' "$hb_err" | grep -qF 'the map is not clearing' \
      && printf '%s' "$hb_err" | grep -qF '0 rows were swept over the last 3 iterations' \
      && printf '%s' "$hb_err" | grep -qF 'the run continues to iteration 10'; then
      pass "stop hook keeps re-feeding a run that swept nothing across the window and says the rate is zero (P1-72)"
    else
      printf '%s\n' "$hb_err"
      fault "stop hook ended, or failed to warn, a run that swept nothing across the window; P1-72 leaves the early end to the stall gate"
    fi

    # The suppressions, each a control against overreach: an open High keeps
    # the fail-fast away (its iterations are not sweep failures), and so does
    # an unparseable severity line, by the same fail-closed parse.
    hb_write_state sess-1 4 10
    hb_state_addkey 'rows_history: 12,11,10'
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T3 (High, runtime, correctness): crash. Acceptance: test.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      for hb_i in 1 2 3 4 5 6 7 8 9; do printf -- '- [ ] row%s: scope\n' "$hb_i"; done
    } > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] \
      && grep -q '^iteration: 5$' "$hb_state"; then
      pass "stop hook keeps the fail-fast away while an open High legitimately outranks the map"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook ended a run early over a High it should have kept alive to fix"
    fi

    hb_write_state sess-1 4 10
    hb_state_addkey 'rows_history: 12,11,10'
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T4: severity missing entirely. Acceptance: test.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ]; then
      pass "stop hook fails closed on an unparseable severity: no early stop over a ledger it cannot read"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook ended a run early over an unparseable ledger line, which the severity floor treats as blocking"
    fi

    # P0-7: the sample filter. Through 1.14.0 every turn end was sampled into
    # rows_history, so the opening audit and every High-fix turn sat in the
    # window as "sweep iterations that swept nothing" and the first sweep
    # turn after the Highs closed projected from them - six of eight rounds
    # in the 2026-08-21 wave ended at iteration 4-5 of 10 on the turn their
    # last High closed. A turn with an open High is not sampled.
    hb_write_state sess-1 2 10
    hb_state_addkey 'rows_history: 26'
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T3 (High, runtime, correctness): crash. Acceptance: test.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      for hb_i in $(seq 1 25); do printf -- '- [ ] row%s: scope\n' "$hb_i"; done
    } > "$hb_proj/PLAN.md"
    hb_write_journal_entries '## iter 2/10 | sess-1-000000 | 2026-01-01 | M8 | done'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^rows_history: 26$' "$hb_state"; then
      pass "stop hook does not sample the sweep history on a turn where an open High held the queue (P0-7)"
    else
      printf '%s\n' "$hb_out"; grep '^rows_history' "$hb_state"
      fault "stop hook sampled a High turn into the sweep history, which is how Carbon's four rounds died at iteration 4"
    fi

    # Nor is an AUDIT turn: it fills the map, it does not sweep it.
    hb_write_state sess-1 1 10
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T1 (Low, docs, documentation): doc gap. Acceptance: grep.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    hb_write_journal_entries '## iter 1/10 | sess-1-000000 | 2026-01-01 | AUDIT | audit'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! grep -q '^rows_history:' "$hb_state"; then
      pass "stop hook does not sample the sweep history on an AUDIT turn (P0-7)"
    else
      printf '%s\n' "$hb_out"; grep '^rows_history' "$hb_state"
      fault "stop hook sampled the opening audit into the sweep history"
    fi

    # A sweep-eligible turn is sampled, the control for both filters.
    hb_write_state sess-1 3 10
    hb_state_addkey 'rows_history: 26'
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      for hb_i in $(seq 1 20); do printf -- '- [ ] row%s: scope\n' "$hb_i"; done
    } > "$hb_proj/PLAN.md"
    hb_write_journal_entries '## iter 3/10 | sess-1-000000 | 2026-01-01 | SWEEP | done'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^rows_history: 26,20$' "$hb_state"; then
      pass "stop hook samples the sweep history on a turn where the map was the top of the queue (P0-7 control)"
    else
      printf '%s\n' "$hb_out"; grep '^rows_history' "$hb_state"
      fault "stop hook stopped sampling sweep-eligible turns, which would disarm the fail-fast entirely"
    fi

    # P0-7: the reserve is the convergence sequence, which is only next when
    # nothing above Low is open. Same history and map, a Medium open: the
    # projection (5) fits the unreserved room (6) and the run continues;
    # Low-only, the reserve applies (room 3) and the run ends.
    hb_write_state sess-1 4 10
    hb_state_addkey 'rows_history: 15,13,11'
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T2 (Medium, runtime, correctness): real bug. Acceptance: test.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      for hb_i in 1 2 3 4 5 6 7 8 9; do printf -- '- [ ] row%s: scope\n' "$hb_i"; done
    } > "$hb_proj/PLAN.md"
    hb_write_journal_entries '## iter 4/10 | sess-1-000000 | 2026-01-01 | SWEEP | done'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] && grep -q '^iteration: 5$' "$hb_state"; then
      pass "stop hook does not reserve the convergence sequence from the sweep room while a Medium is open (P0-7)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook ended a run whose map fits the budget once the reserve it cannot use yet is left out"
    fi
    hb_write_state sess-1 4 10
    hb_state_addkey 'rows_history: 15,13,11'
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T1 (Low, docs, documentation): doc gap. Acceptance: grep.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    hb_err="$(hb_run sess-1 'worked the task' '' 2>&1 1>/dev/null)"
    if [ -f "$hb_state" ] \
      && printf '%s' "$hb_err" | grep -qF 'needs about 5 more sweep iterations against 3 available after reserving 3 for the convergence sequence'; then
      pass "stop hook still reserves the convergence sequence in the arithmetic when only Lows are open, and keeps the run (P0-7 control under P1-72)"
    else
      printf '%s\n' "$hb_err"
      fault "stop hook stopped reserving the convergence sequence on a Low-only ledger, or ended the run over it"
    fi

    # P0-7 replay: Carbon run 74e5d096 turn by turn, the hook keeping its own
    # history. Audit at 26 unswept with a High filed; a High fix at 25 with
    # the High still open; a sweep to 20 with the High still open; the High
    # closed at 19. Under 1.14.0 the fourth turn ended the run (history
    # 26,25,20,19 - 7 rows over 3 turns, 19 left, room 3); now only the
    # fourth turn is a sample and the run continues.
    hb_write_state sess-1 1 10
    hb_carbon_turn() { # $1 iteration, $2 type, $3 severity-or-NONE, $4 unswept
      {
        printf '# Backlog\n\n## Now\n'
        [ "$3" = NONE ] || printf -- '- [ ] T9 (%s, runtime, correctness): x. Acceptance: y.\n' "$3"
        printf '\n## Next\n\n## Later\n\n## Converged\n'
      } > "$hb_proj/BACKLOG.md"
      {
        printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
        for hb_i in $(seq 1 "$4"); do printf -- '- [ ] row%s: scope\n' "$hb_i"; done
      } > "$hb_proj/PLAN.md"
      hb_write_journal_entries "## iter $1/10 | sess-1-000000 | 2026-01-01 | $2 | done"
      hb_run sess-1 'worked the task' '' >/dev/null 2>"$hb_tmp/carbon-err.txt"
    }
    hb_carbon_turn 1 AUDIT High 26
    hb_carbon_turn 2 M8 High 25
    hb_carbon_turn 3 SWEEP High 20
    hb_carbon_turn 4 M12 NONE 19
    if [ -f "$hb_state" ] && grep -q '^iteration: 5$' "$hb_state" \
      && grep -q '^rows_history: 19$' "$hb_state"; then
      pass "stop hook keeps the Carbon 74e5d096 round alive at iteration 4 (P0-7 replay: High turns are not sweep samples)"
    else
      cat "$hb_tmp/carbon-err.txt"; grep '^rows_history\|^iteration' "$hb_state" 2>/dev/null
      fault "stop hook ended the Carbon replay at iteration 4 of 10 with 19 rows unswept, the 2026-08-21 failure"
    fi

    # P2-21: run telemetry. JOURNAL.md is prose - enough for one run, useless
    # across fifty - so the numbers this hook already computes are also
    # written as JSON, one record per turn end. It is COMMITTED under
    # .jeffy/metrics/ rather than gitignored, following this tree's own model
    # (.jeffy is loop memory, the checkpoints commit all of it, only the
    # transient state file is ignored), and it lands inside a path the
    # loop-memory exclusion list already covers - telemetry that registered as
    # progress would manufacture the very signal it exists to measure.
    rm -rf "$hb_proj/.jeffy/metrics"
    hb_write_state sess-1 3 10
    hb_out="$(hb_run sess-1 'worked the task' '')"
    hb_metrics="$(find "$hb_proj/.jeffy/metrics" -name '*.jsonl' -type f 2>/dev/null | head -n 1)"
    if [ -n "$hb_metrics" ] && [ "$(wc -l < "$hb_metrics" | tr -d '[:space:]')" = "1" ] \
      && jq -e '.iteration == 3 and has("evaluator_invocations") and has("content_tree_hash")' "$hb_metrics" >/dev/null 2>&1; then
      pass "stop hook writes one valid telemetry record per turn end"
    else
      printf 'metrics=[%s]\n' "$hb_metrics"
      fault "stop hook wrote no usable telemetry record at turn end"
    fi

    # Appends rather than overwrites: a run's record is its whole arc.
    hb_write_state sess-1 4 10
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(wc -l < "$hb_metrics" | tr -d '[:space:]')" = "2" ] \
      && [ "$(jq -s '[.[].iteration] | join(",")' "$hb_metrics" | tr -d '"')" = "3,4" ]; then
      pass "telemetry appends one record per turn rather than overwriting the run's arc"
    else
      fault "the telemetry file did not accumulate across turns"
    fi

    # Never a cost figure: nothing here can measure spend, so nothing claims to.
    if jq -e '.cost_estimate_usd == null' "$hb_metrics" >/dev/null 2>&1; then
      pass "telemetry records a null cost rather than a number nothing measured"
    else
      fault "telemetry carries a fabricated cost estimate"
    fi

    # And the record itself must never read as progress to either tree gate.
    if printf '%s' '.jeffy/metrics/x.jsonl' | grep -qE "$(sed -n 's/^JEFFY_LOOP_MEMORY_RE=.\(.*\).$/\1/p' "$hb_hook")"; then
      pass "a telemetry write lands inside loop memory, so it cannot register as progress"
    else
      fault "the metrics path is outside the loop-memory exclusion list; writing telemetry would look like work"
    fi

    # P2-29: the record that matters most is the one the run ends on, and it
    # was the only one never written - the write sat at the foot of the file,
    # after every branch that ends a run had already exited, so three targets
    # came up four records short across four runs each and every gap was a
    # closing turn. A run ended by budget exhaustion has to leave one behind
    # exactly as a re-feed does; it is an EXIT trap now rather than a
    # trailing block, so the record does not depend on which branch ends the
    # turn.
    rm -rf "$hb_proj/.jeffy/metrics"
    hb_write_state sess-1 3 3
    hb_out="$(hb_run sess-1 'still working' '')"
    hb_endm="$(find "$hb_proj/.jeffy/metrics" -name '*.jsonl' -type f 2>/dev/null | head -n 1)"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && [ -n "$hb_endm" ] \
      && [ "$(wc -l < "$hb_endm" | tr -d '[:space:]')" = "1" ] \
      && jq -e '.iteration == 3 and .budget == 3' "$hb_endm" >/dev/null 2>&1; then
      pass "a run ended by budget exhaustion still writes its closing telemetry record"
    else
      printf 'endm=[%s] out=[%s]\n' "$hb_endm" "$hb_out"
      fault "the turn that ended the run left no telemetry record (the closing turn is the one that matters)"
    fi
    hb_write_state sess-1 3 10

    # The reader runs clean on populated, empty, and absent directories: a
    # stats tool that dies on an untouched project is a stats tool nobody runs.
    if bash scripts/jeffy-stats.sh "$hb_proj" >/dev/null 2>&1 \
      && bash scripts/jeffy-stats.sh "$hb_tmp" >/dev/null 2>&1; then
      pass "jeffy-stats reads a populated project and an untouched one without failing"
    else
      fault "jeffy-stats failed on a populated or an empty project"
    fi
    rm -rf "$hb_proj/.jeffy/metrics"

    # 1.28.0: the transcript-usage reader. Tokens are counted once per API
    # message (a transcript repeats a message's usage on every content-block
    # entry), the sub-agent transcripts beside the session are included, the
    # two cache-write tiers stay apart because they are priced apart, and an
    # API failure's <synthetic> entry is neither a message nor the context.
    hb_tu="skills/jeffy/hooks/lib/transcript-usage.sh"
    mkdir -p "$hb_tmp/usage/subagents"
    cat > "$hb_tmp/usage.jsonl" <<'TUEOF'
{"type":"user","timestamp":"2026-01-01T00:00:01.000Z","message":{"role":"user","content":"hi"}}
{"type":"assistant","timestamp":"2026-01-01T00:00:02.000Z","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_creation_input_tokens":1000,"cache_read_input_tokens":20000,"output_tokens":50,"cache_creation":{"ephemeral_1h_input_tokens":1000,"ephemeral_5m_input_tokens":0}}}}
{"type":"assistant","timestamp":"2026-01-01T00:00:03.000Z","message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":0,"cache_creation_input_tokens":500,"cache_read_input_tokens":21000,"output_tokens":80,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":500}}}}
{"type":"system","subtype":"compact_boundary","timestamp":"2026-01-01T00:00:04.000Z"}
{"type":"assistant","timestamp":"2026-01-01T00:00:05.000Z","message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":0,"cache_creation_input_tokens":500,"cache_read_input_tokens":21000,"output_tokens":80,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":500}}}}
{"type":"assistant","timestamp":"2026-01-01T00:00:06.000Z","message":{"id":"m3","model":"claude-opus-5-5","usage":{"input_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":30000,"output_tokens":120}}}
{"type":"assistant","timestamp":"2026-01-01T00:00:07.000Z","message":{"id":"m3b","model":"claude-opus-5-5","content":[{"type":"text","text":"no usage here"}]}}
{"type":"assistant","timestamp":"2026-01-01T00:00:08.000Z","message":{"id":"syn1","model":"<synthetic>","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}
TUEOF
    cat > "$hb_tmp/usage/subagents/agent-x.jsonl" <<'TUEOF'
{"type":"assistant","timestamp":"2026-01-01T00:00:09.000Z","message":{"id":"s1","model":"claude-opus-5-5","usage":{"input_tokens":1,"cache_creation_input_tokens":200,"cache_read_input_tokens":4000,"output_tokens":30,"cache_creation":{"ephemeral_1h_input_tokens":200,"ephemeral_5m_input_tokens":0}}}}
TUEOF
    hb_tu_a="$(bash "$hb_tu" "$hb_tmp/usage.jsonl" 2>/dev/null)"
    if printf '%s' "$hb_tu_a" | jq -e '.api_messages == 4 and .tokens_input == 16
        and .tokens_cache_write_5m == 500 and .tokens_cache_write_1h == 1200
        and .tokens_cache_read == 75000 and .tokens_output == 280
        and .context_tokens_last == 30005 and .context_tokens_peak == 30005
        and .model == "claude-opus-5-5"' >/dev/null 2>&1; then
      pass "transcript-usage counts each API message once across the main and sub-agent files, splits the write tiers, drops synthetic entries and reads context from the main file"
    else
      printf 'tu=[%s]\n' "$hb_tu_a"
      fault "transcript-usage miscounted the fixture session (expected 4 messages, 16/500/1200/75000/280, context 30005)"
    fi
    hb_tu_b="$(bash "$hb_tu" "$hb_tmp/usage.jsonl" 2026-01-01T00:00:03Z 2>/dev/null)"
    if printf '%s' "$hb_tu_b" | jq -e '.api_messages == 3 and .tokens_input == 6
        and .tokens_output == 230 and .context_tokens_last == 30005' >/dev/null 2>&1; then
      pass "transcript-usage excludes messages before the since bound"
    else
      printf 'tu=[%s]\n' "$hb_tu_b"
      fault "transcript-usage counted messages before the since bound"
    fi
    hb_tu_c="$(bash "$hb_tu" "$hb_tmp/no-such.jsonl" 2>&1)"; hb_tu_rc=$?
    if [ "$hb_tu_rc" = "1" ] && [ -z "$hb_tu_c" ]; then
      pass "transcript-usage stays silent and returns 1 on an unreadable path"
    else
      printf 'rc=%s out=[%s]\n' "$hb_tu_rc" "$hb_tu_c"
      fault "transcript-usage did not return 1 silently on an unreadable path"
    fi
    if command -v cygpath >/dev/null 2>&1; then
      hb_tu_p="$(cygpath -w "$hb_tmp/usage.jsonl")"
    else
      hb_tu_dir="$hb_tmp/C:\new\tab\375"
      mkdir -p "$hb_tu_dir"
      cp "$hb_tmp/usage.jsonl" "$hb_tu_dir/usage.jsonl"
      cp -R "$hb_tmp/usage" "$hb_tu_dir/usage"
      hb_tu_p="$hb_tu_dir/usage.jsonl"
    fi
    hb_tu_d="$(bash "$hb_tu" "$hb_tu_p" 2>/dev/null)"
    if [ -n "$hb_tu_a" ] && [ "$hb_tu_d" = "$hb_tu_a" ]; then
      pass "transcript-usage opens the path it was given, backslashes and all, and its subagents folder beside it"
    else
      printf 'path=[%s] tu=[%s]\n' "$hb_tu_p" "$hb_tu_d"
      fault "transcript-usage read a different session through a backslashed path"
    fi

    # 1.28.0: every metrics record carries what the session has consumed, so
    # a run's cost is read from its own records rather than estimated. The
    # figures are cumulative over the session since the run's started_at, and
    # the measurement never ends a run: an unreadable transcript leaves the
    # fields null and the turn goes on as before.
    hb_tm="$hb_proj/.jeffy/metrics/sess-1-000000.jsonl"
    hb_write_state sess-1 3 10; hb_write_journal 3 10
    hb_out="$(hb_run sess-1 'worked the task' "$hb_tmp/usage.jsonl")"
    if [ -f "$hb_tm" ] && tail -n 1 "$hb_tm" | jq -e '.session8 == "sess-1"
        and .api_messages == 4 and .tokens_input == 16
        and .tokens_cache_write_5m == 500 and .tokens_cache_write_1h == 1200
        and .tokens_cache_read == 75000 and .tokens_output == 280
        and .context_tokens_last == 30005 and .context_tokens_peak == 30005
        and .model == "claude-opus-5-5" and .iter_type == "T1"
        and .cost_estimate_usd == null' >/dev/null 2>&1 \
      && printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF 'context 30005 tokens' \
      && hb_end_clean; then
      pass "every metrics record carries the session's cumulative tokens, its live context and the iteration type, and RUN STATE states the context in tokens"
    else
      printf 'rec=[%s] out=[%s]\n' "$(tail -n 1 "$hb_tm" 2>/dev/null)" "$hb_out"
      fault "the metrics record or RUN STATE is missing the session's token figures"
    fi
    hb_write_state sess-1 3 10
    awk '{ if ($0 ~ /^started_at: /) print "started_at: 2026-01-01T00:00:03Z"; else print }' "$hb_state" > "$hb_state.k" && mv "$hb_state.k" "$hb_state"
    hb_write_journal 3 10
    hb_run sess-1 'worked the task' "$hb_tmp/usage.jsonl" >/dev/null
    hb_tm3="$hb_proj/.jeffy/metrics/sess-1-000003.jsonl"
    if [ -f "$hb_tm3" ] && tail -n 1 "$hb_tm3" | jq -e '.api_messages == 3
        and .tokens_output == 230 and .iter_type == null' >/dev/null 2>&1; then
      pass "the token figures start at the run's started_at, so conversation before the launch is not billed to it"
    else
      printf 'rec=[%s]\n' "$(tail -n 1 "$hb_tm3" 2>/dev/null)"
      fault "the token figures counted conversation from before the run's started_at"
    fi
    hb_write_state sess-1 3 10; hb_write_journal 3 10
    printf '%s\n' '{"type":"assistant","timestamp":"2026-01-01T00:00:10.000Z","message":{"id":"m4","model":"claude-opus-5-5","usage":{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":31000,"output_tokens":10,"cache_creation":{"ephemeral_1h_input_tokens":100,"ephemeral_5m_input_tokens":0}}}}' >> "$hb_tmp/usage.jsonl"
    printf '%s\n' '{"type":"assistant","timestamp":"2026-01-01T00:00:11.000Z","message":{"id":"s2","model":"claude-opus-5-5","usage":{"input_tokens":3,"cache_creation_input_tokens":50,"cache_read_input_tokens":5000,"output_tokens":20,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":50}}}}' >> "$hb_tmp/usage/subagents/agent-x.jsonl"
    hb_run sess-1 'worked the task' "$hb_tmp/usage.jsonl" >/dev/null
    if tail -n 1 "$hb_tm" | jq -e '.api_messages == 6 and .tokens_input == 21
        and .tokens_cache_write_5m == 550 and .tokens_cache_write_1h == 1300
        and .tokens_cache_read == 111000 and .tokens_output == 310
        and .context_tokens_last == 31102 and .context_tokens_peak == 31102' >/dev/null 2>&1; then
      pass "a sub-agent file that grew between two turns is counted once, in the turn after it grew"
    else
      printf 'rec=[%s]\n' "$(tail -n 1 "$hb_tm" 2>/dev/null)"
      fault "a sub-agent file that grew between two turns was miscounted"
    fi
    hb_write_state sess-1 3 10; hb_write_journal 3 10
    hb_out="$(hb_run sess-1 'worked the task' "$hb_tmp/no-such.jsonl")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] && hb_end_clean \
      && tail -n 1 "$hb_tm" | jq -e '.session8 == "sess-1" and .api_messages == null
        and .tokens_cache_read == null and .context_tokens_last == null' >/dev/null 2>&1; then
      pass "an unreadable transcript leaves every token field null and ends nothing"
    else
      printf 'rec=[%s] out=[%s]\n' "$(tail -n 1 "$hb_tm" 2>/dev/null)" "$hb_out"
      fault "an unreadable transcript changed the turn's outcome or left token figures behind"
    fi
    rm -rf "$hb_proj/.jeffy/metrics"

    # 1.28.0: jeffy-stats reads the token fields. A run's figures are each
    # session's last record summed (the records are cumulative per session),
    # weights and a price come only from the operator because the cache-read
    # multiplier differs by model, and the per-type table is built from
    # per-record deltas so an iteration is charged what it alone consumed.
    mkdir -p "$hb_proj/.jeffy/metrics"
    cat > "$hb_proj/.jeffy/metrics/aaaaaaaa-010101.jsonl" <<'JSEOF'
{"run_token":"aaaaaaaa-010101","iteration":1,"budget":10,"session8":"s1","iter_type":"AUDIT","tokens_input":100,"tokens_cache_write_5m":0,"tokens_cache_write_1h":0,"tokens_cache_read":1000000,"tokens_output":1000,"cost_estimate_usd":null}
{"run_token":"aaaaaaaa-010101","iteration":2,"budget":10,"session8":"s1","iter_type":"T1","tokens_input":100,"tokens_cache_write_5m":0,"tokens_cache_write_1h":0,"tokens_cache_read":3000000,"tokens_output":1400,"cost_estimate_usd":null}
{"run_token":"aaaaaaaa-010101","iteration":3,"budget":10,"session8":"s2","iter_type":"T2","tokens_input":50,"tokens_cache_write_5m":0,"tokens_cache_write_1h":0,"tokens_cache_read":500000,"tokens_output":100,"cost_estimate_usd":null}
JSEOF
    printf '%s\n' '{"run_token":"bbbbbbbb-020202","iteration":1,"budget":3,"cost_estimate_usd":null}' > "$hb_proj/.jeffy/metrics/bbbbbbbb-020202.jsonl"
    hb_js0="$(bash scripts/jeffy-stats.sh "$hb_proj" 2>&1)"
    hb_js1="$(bash scripts/jeffy-stats.sh "$hb_proj" --weights 1,1.25,2,0.1,5 --input-price 4 2>&1)"
    hb_js2="$(bash scripts/jeffy-stats.sh "$hb_proj" --weights 1,1.25,2,0.05,5 --input-price 4 2>&1)"
    hb_js3="$(bash scripts/jeffy-stats.sh "$hb_proj" --weights 1,2,3 2>&1 >/dev/null)"; hb_js3_rc=$?
    if printf '%s\n' "$hb_js0" | awk '$1 == "aaaaaaaa-010101" && $8 == "3.5" && $9 == "1" { a = 1 }
          $1 == "bbbbbbbb-020202" && $8 == "-" && $9 == "-" { b = 1 }
          $1 == "AUDIT" && $2 == "1" && $3 == "1.0" && $4 == "1" { t = 1 }
          $1 == "task" && $2 == "2" && $3 == "2.5" && $4 == "0" { k = 1 }
          END { exit !(a && b && t && k) }' \
      && printf '%s\n' "$hb_js1" | awk '$1 == "aaaaaaaa-010101" && $10 == "0.4" && $11 == "98" && $12 == "1.43" { a = 1 }
          $1 == "bbbbbbbb-020202" && $10 == "-" && $11 == "-" && $12 == "-" { b = 1 }
          END { exit !(a && b) }' \
      && printf '%s\n' "$hb_js2" | awk '$1 == "aaaaaaaa-010101" && $10 == "0.2" && $11 == "96" && $12 == "0.73" { a = 1 }
          END { exit !a }' \
      && [ "$hb_js3_rc" = "2" ] && printf '%s' "$hb_js3" | grep -qF -- '--weights'; then
      pass "jeffy-stats sums each session's last record per run, weights by the given vector, prices by the given input price, pools iteration types from per-record deltas and prints - for unmeasured runs"
    else
      printf 'default:\n%s\n0.1x:\n%s\n0.05x:\n%s\nbad weights rc=%s [%s]\n' "$hb_js0" "$hb_js1" "$hb_js2" "$hb_js3_rc" "$hb_js3"
      fault "jeffy-stats misread the token fields of a measured run or an unmeasured one"
    fi
    rm -f "$hb_proj/.jeffy/metrics/aaaaaaaa-010101.jsonl" "$hb_proj/.jeffy/metrics/bbbbbbbb-020202.jsonl"

    # --rules: each rule's fires by path, read from the fire logs, against the
    # Stop hook's own list of names. The sandbox holds two runs with a fire
    # log - one checked out with CRLF line ends, which is what `* text=auto`
    # gives a committed log on Windows, and one firing a name this engine does
    # not carry - and one older run with refused declarations and no log.
    js_proj="$hb_tmp/rules-proj"
    mkdir -p "$js_proj/.jeffy/metrics"
    printf '{"declaration":{"verdict":"refused","reason":"x"}}\n{"declaration":{"verdict":"refused","reason":"y"}}\n{"declaration":null}\n' > "$js_proj/.jeffy/metrics/dddddddd-150000.jsonl"
    printf '{"declaration":{"verdict":"refused","reason":"z"}}\n' > "$js_proj/.jeffy/metrics/aaaaaaaa-120000.jsonl"
    js_plain_before="$(bash scripts/jeffy-stats.sh "$js_proj" 2>&1)"
    printf '100\t3\tlint\tbacklog-open-high-medium\n101\t3\tlint\tbacklog-open-high-medium\n102\t3\tdeclaration\tbacklog-open-high-medium\n' > "$js_proj/.jeffy/metrics/aaaaaaaa-120000.fires.tsv"
    printf '103\t1\tlint\tbacklog-open-high-medium\r\n104\t2\tend\tstall-two-flat\r\n105\t2\tdeclaration\tretired-rule-x\r\n' > "$js_proj/.jeffy/metrics/bbbbbbbb-130000.fires.tsv"
    js_n="$(bash skills/jeffy/hooks/stop-hook.sh --rules < /dev/null | sort -u | grep -c .)"
    js_r="$(bash scripts/jeffy-stats.sh "$js_proj" --rules 2>&1)"; js_rc=$?
    js_fault() { printf 'rc=%s\n%s\n' "$js_rc" "$js_r"; fault "$1"; }
    if [ "$js_rc" -eq 0 ] && printf '%s\n' "$js_r" | grep -qE '^backlog-open-high-medium +3 +1 +0 +2$'; then
      pass "jeffy-stats --rules counts each rule's fires by path and the runs it fired in"
    else
      js_fault "jeffy-stats --rules miscounted a rule's fires by path, or the runs it fired in"
    fi
    if printf '%s\n' "$js_r" | grep -qE '^stall-two-flat +0 +0 +1 +1$'; then
      pass "a fire log with CRLF line ends counts the same"
    else
      js_fault "a fire log with CRLF line ends was miscounted"
    fi
    if [ "$js_n" -gt 2 ] && printf '%s\n' "$js_r" | grep -qx "never fired: $((js_n - 2)) of $js_n" \
      && printf '%s\n' "$js_r" | grep -qx '  inventory-row-stale'; then
      pass "a rule that never fired is counted against the engine's own list and named"
    else
      js_fault "a rule that never fired was not counted against the engine's list ($js_n names), or not named"
    fi
    if printf '%s\n' "$js_r" | grep -qx '  retired-rule-x  1 fire(s)'; then
      pass "a fired id this engine does not carry is listed, not dropped"
    else
      js_fault "a fired id this engine does not carry was dropped"
    fi
    if printf '%s\n' "$js_r" | grep -qx 'refused declarations in runs with no fire log: 2'; then
      pass "refused declarations older than the fire log are counted as unidentified, once"
    else
      js_fault "refused declarations in runs with no fire log were not counted, or a run with a log was counted too"
    fi
    # An unknown flag exits 2 as well, so the refusal is read by its reason.
    js_mix="$(bash scripts/jeffy-stats.sh "$js_proj" --rules --weights 1,1,1,1,1 2>&1)"; js_mix_rc=$?
    if [ "$js_mix_rc" -eq 2 ] && printf '%s\n' "$js_mix" | grep -qF 'takes no --weights or --input-price'; then
      pass "jeffy-stats refuses --rules beside a token flag, and says why"
    else
      printf 'rc=%s\n%s\n' "$js_mix_rc" "$js_mix"
      fault "jeffy-stats took --rules beside a token flag, or refused it without saying why (exit $js_mix_rc)"
    fi
    # The rule list is the hook's own, so the script alone cannot answer.
    mkdir -p "$hb_tmp/stats-alone/scripts" && cp scripts/jeffy-stats.sh "$hb_tmp/stats-alone/scripts/"
    js_alone="$(bash "$hb_tmp/stats-alone/scripts/jeffy-stats.sh" "$js_proj" --rules 2>&1)"; js_alone_rc=$?
    if [ "$js_alone_rc" -eq 2 ] && printf '%s\n' "$js_alone" | grep -qF 'which is not there; run it from a clone.'; then
      pass "jeffy-stats --rules without the Stop hook beside it stops and says where it looked"
    else
      printf 'rc=%s\n%s\n' "$js_alone_rc" "$js_alone"
      fault "jeffy-stats --rules ran with no Stop hook to read the rule list from (exit $js_alone_rc)"
    fi
    if [ "$(bash scripts/jeffy-stats.sh "$js_proj" 2>&1)" = "$js_plain_before" ]; then
      pass "jeffy-stats without --rules prints what it printed before (control)"
    else
      fault "a fire log changed what jeffy-stats prints without --rules"
    fi
    # Damaged input is said, never read as zero: a turn-record file with one
    # line that is not JSON between two refused declarations, and a fire log
    # with one line cut short of its rule.
    js_dmg="$hb_tmp/rules-damaged"
    mkdir -p "$js_dmg/.jeffy/metrics"
    printf '{"declaration":{"verdict":"refused","reason":"x"}}\nnot json\n{"declaration":{"verdict":"refused","reason":"y"}}\n' > "$js_dmg/.jeffy/metrics/eeeeeeee-160000.jsonl"
    printf '106\t1\tlint\tbacklog-open-high-medium\n107\t1\tlint\n' > "$js_dmg/.jeffy/metrics/ffffffff-170000.fires.tsv"
    js_d="$(bash scripts/jeffy-stats.sh "$js_dmg" --rules 2>&1)"
    if printf '%s\n' "$js_d" | grep -qx 'refused declarations in runs with no fire log: 2' \
      && printf '%s\n' "$js_d" | grep -qx 'turn-record lines not read in those runs: 1'; then
      pass "a turn-record line that is not JSON is said, and does not void its file's refused declarations"
    else
      printf '%s\n' "$js_d"
      fault "one damaged turn-record line zeroed its file's refused declarations, or was not said"
    fi
    if printf '%s\n' "$js_d" | grep -qE '^backlog-open-high-medium +1 +0 +0 +1$' \
      && printf '%s\n' "$js_d" | grep -qx 'fire lines not read (not four tab-separated fields): 1'; then
      pass "a fire line cut short of a field is said, not dropped"
    else
      printf '%s\n' "$js_d"
      fault "a fire line cut short of a field was dropped without a word, or took a good line with it"
    fi
    # A hook that lists no name would make every fired rule a stranger.
    mkdir -p "$hb_tmp/stats-mute/scripts" "$hb_tmp/stats-mute/skills/jeffy/hooks" \
      && cp scripts/jeffy-stats.sh "$hb_tmp/stats-mute/scripts/" \
      && printf '#!/usr/bin/env bash\nexit 0\n' > "$hb_tmp/stats-mute/skills/jeffy/hooks/stop-hook.sh"
    js_mute="$(bash "$hb_tmp/stats-mute/scripts/jeffy-stats.sh" "$js_proj" --rules 2>&1)"; js_mute_rc=$?
    if [ "$js_mute_rc" -eq 2 ] && printf '%s\n' "$js_mute" | grep -qF 'listed no rule name'; then
      pass "jeffy-stats --rules stops when the Stop hook lists no rule name"
    else
      printf 'rc=%s\n%s\n' "$js_mute_rc" "$js_mute"
      fault "jeffy-stats --rules printed a table against an empty rule list (exit $js_mute_rc)"
    fi

    # P2-26: context pressure, measured from the transcript rather than
    # counted in iterations. The engine re-feeds one session, so context
    # accumulates within a run; an iteration ordinal is a proxy for that,
    # while the transcript is the thing itself. Advisory only, and the
    # threshold is off unless the state file sets one - the same refusal to
    # publish an unmeasured constant that leaves the time ceilings off.
    hb_ctx="$hb_tmp/transcript.jsonl"
    : > "$hb_ctx"
    for hb_i in $(seq 1 200); do printf '{"n":%s,"pad":"aaaaaaaaaaaaaaaaaaaa"}\n' "$hb_i" >> "$hb_ctx"; done
    hb_ctx_now="$(wc -c < "$hb_ctx" | tr -d '[:space:]')"

    hb_write_state sess-1 3 10
    hb_state_addkey "context_base_bytes: $((hb_ctx_now / 4))"
    hb_state_addkey 'max_context_growth: 3'
    hb_out="$(hb_run sess-1 'worked the task' "$hb_ctx")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONTEXT PRESSURE' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'the closing rule still governs'; then
      pass "stop hook advises on measured context growth past a declared threshold, without ending the run"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook said nothing about a transcript that quadrupled inside one run"
    fi

    # Advisory means advisory: the run continues and the counter advances.
    hb_write_state sess-1 3 10
    hb_state_addkey "context_base_bytes: $((hb_ctx_now / 4))"
    hb_state_addkey 'max_context_growth: 3'
    hb_out="$(hb_run sess-1 'worked the task' "$hb_ctx")"
    if [ -f "$hb_state" ] && grep -q '^iteration: 4$' "$hb_state"; then
      pass "the context-pressure note never ends a run or forfeits a declared budget"
    else
      printf '%s\n' "$hb_out"
      fault "the context-pressure note stopped a run it is only allowed to advise"
    fi

    # No threshold means no note, and the growth is still reported so the
    # operator sees the number without one being imposed.
    hb_write_state sess-1 3 10
    hb_state_addkey "context_base_bytes: $((hb_ctx_now / 4))"
    hb_out="$(hb_run sess-1 'worked the task' "$hb_ctx")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONTEXT PRESSURE' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qE 'context [0-9]+\.[0-9]x'; then
      pass "with no threshold set, context growth is reported and never nagged about"
    else
      printf '%s\n' "$hb_out"
      fault "context growth was either enforced without a threshold or dropped from the run state"
    fi

    # An unreachable transcript is an infrastructure gap, not evidence.
    hb_write_state sess-1 3 10
    hb_state_addkey "context_base_bytes: $((hb_ctx_now / 4))"
    hb_state_addkey 'max_context_growth: 3'
    hb_out="$(hb_run sess-1 'worked the task' "$hb_tmp/no-such-transcript.jsonl")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONTEXT PRESSURE'; then
      pass "an unreadable transcript path leaves the context signal silent rather than guessing"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook invented a context figure from a transcript it could not read"
    fi

    # P1-49: the time ceilings. A turn budget counts turns and a turn is
    # unbounded in time, so these bound the run in hours. Both default to off,
    # which is itself checked: a run with no keys must behave exactly as it
    # did before this shipped. What matters most here is the precedence - a
    # ceiling that preempted the closing extension would kill runs three
    # iterations from a certified declaration, which is worse than the
    # unbounded turn it was protecting against.
    hb_now="$(date +%s)"

    hb_write_state sess-1 3 10
    hb_state_addkey "run_started_at: $((hb_now - 7200))"
    hb_state_addkey 'max_wall_clock_seconds: 3600'
    hb_err="$(hb_run sess-1 'worked the task' '' 2>&1 1>/dev/null)"
    if [ ! -f "$hb_state" ] && printf '%s' "$hb_err" | grep -qF 'wall-clock ceiling'; then
      pass "stop hook ends a run that passed its wall-clock ceiling, out of time rather than out of turns"
    else
      printf '%s\n' "$hb_err"
      fault "stop hook ran past its declared wall-clock ceiling"
    fi

    hb_write_state sess-1 3 10
    hb_state_addkey "run_started_at: $((hb_now - 999999))"
    hb_state_addkey 'max_wall_clock_seconds: 0'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'no ceiling set'; then
      pass "a wall-clock ceiling of 0 disables enforcement and still reports elapsed time"
    else
      printf '%s\n' "$hb_out"
      fault "max_wall_clock_seconds: 0 did not disable the ceiling, or the run state dropped the wall figure"
    fi

    # Malformed epochs are an infrastructure gap, not evidence: fail open with
    # a note, the way every other unparseable state value here does.
    hb_write_state sess-1 3 10
    hb_state_addkey 'run_started_at: not-an-epoch'
    hb_state_addkey 'max_wall_clock_seconds: 60'
    hb_out="$(hb_run sess-1 'worked the task' '' 2>"$hb_tmp/hb_err.txt")"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] \
      && grep -q 'not an epoch integer' "$hb_tmp/hb_err.txt"; then
      pass "a malformed run_started_at fails open with a diagnostic rather than trapping the session"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook mishandled a malformed epoch in the wall-clock ceiling"
    fi

    # A run with none of the keys is the pre-1.13.0 shape and must be untouched.
    hb_write_state sess-1 3 10
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'wall '; then
      pass "a state file with no time keys behaves exactly as it did before the ceilings shipped"
    else
      printf '%s\n' "$hb_out"
      fault "the time ceilings changed the behaviour of a state file that declares none"
    fi

    # Per-iteration overrun: the note first, the stop only on the second.
    hb_write_state sess-1 3 10
    hb_state_addkey "iteration_started_at: $((hb_now - 600))"
    hb_state_addkey 'max_iteration_seconds: 60'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'ITERATION OVERRUN' \
      && grep -q '^overrun: 1$' "$hb_state"; then
      pass "a long iteration draws an ITERATION OVERRUN note and arms the second strike"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook said nothing about an iteration that blew its per-iteration ceiling"
    fi

    hb_write_state sess-1 3 10
    hb_state_addkey "iteration_started_at: $((hb_now - 600))"
    hb_state_addkey 'max_iteration_seconds: 60'
    hb_state_addkey 'overrun: 1'
    hb_err="$(hb_run sess-1 'worked the task' '' 2>&1 1>/dev/null)"
    if [ ! -f "$hb_state" ] && printf '%s' "$hb_err" | grep -qF 'two consecutive iterations exceeded'; then
      pass "two consecutive per-iteration overruns end the run"
    else
      printf '%s\n' "$hb_err"
      fault "the second consecutive overrun did not end the run"
    fi

    # Precedence, and this is the one that matters: a ceiling never robs a run
    # of the closing extension it just earned.
    hb_write_state sess-1 10 10
    hb_state_addkey "run_started_at: $((hb_now - 999999))"
    hb_state_addkey 'max_wall_clock_seconds: 60'
    hb_write_backlog ''
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      printf -- '- [x] rowA: swept at abc123 - probed\n'
    } > "$hb_proj/PLAN.md"
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && [ -f "$hb_state" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CLOSING EXTENSION'; then
      pass "a blown wall-clock ceiling yields to a closing extension granted the same turn"
    else
      printf '%s\n' "$hb_out"
      fault "a time ceiling preempted the closing extension, killing a run at its finish line"
    fi

    # HB-1: ...and on every turn inside the window it granted. The flag is
    # stamped once, on the granting re-feed, and the turn after it is the gate
    # turn the window exists to buy; both ceilings ended the run there, against
    # usage.md and SKILL.md ("neither preempts a closing extension").
    hb_write_state sess-1 11 12
    hb_state_addkey 'extension_granted: 1'
    hb_state_addkey "run_started_at: $((hb_now - 999999))"
    hb_state_addkey 'max_wall_clock_seconds: 60'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^iteration: 12$' "$hb_state" && hb_end_clean; then
      pass "a blown wall-clock ceiling yields inside the closing extension window, not only on the granting turn (HB-1)"
    else
      printf '%s\n' "$hb_out"
      fault "the wall-clock ceiling ended the run inside the closing extension window it had yielded to one turn earlier"
    fi
    hb_write_state sess-1 11 12
    hb_state_addkey 'extension_granted: 1'
    hb_state_addkey "iteration_started_at: $((hb_now - 600))"
    hb_state_addkey 'max_iteration_seconds: 60'
    hb_state_addkey 'overrun: 1'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && grep -q '^iteration: 12$' "$hb_state" && hb_end_clean; then
      pass "a second per-iteration overrun yields inside the closing extension window (HB-1)"
    else
      printf '%s\n' "$hb_out"
      fault "the per-iteration ceiling ended the run inside the closing extension window"
    fi

    # And never a VALID converged promise: acceptance exits inside the
    # promise case, before the ceilings. The word valid is load-bearing and
    # this fixture is the proof: its first shipped shape inherited a journal
    # from the extension scenarios, the promise fell through on that
    # violation, the ceiling ate the run before the violation could re-feed,
    # and state-deleted-plus-empty-stdout read as acceptance for two
    # releases - the exact indistinguishability P2-34 names. The fixture now
    # stages a genuinely valid convergence and asserts the run did not end
    # by a ceiling.
    hb_write_state sess-1 3 10
    hb_state_addkey "run_started_at: $((hb_now - 999999))"
    hb_state_addkey 'max_wall_clock_seconds: 60'
    hb_write_backlog ''
    hb_write_journal 3 10
    hb_write_plan 'exit 0'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ -z "$hb_out" ] && [ ! -f "$hb_state" ] && hb_end_clean; then
      pass "a valid converged promise is unaffected by a blown wall-clock ceiling"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err_cap.txt" 2>/dev/null
      fault "a time ceiling disturbed a valid convergence"
    fi

    # HB-7: the ceilings measure the iteration to the turn end, never the
    # hook's own Verify re-run. A quick iteration whose declaration the re-run
    # refused was charged the re-run's seconds as an overrun, and on a second
    # strike the run ended before the rejection was delivered. "exited 1" is
    # what proves the re-run happened: a refusal on an earlier check would
    # pass the rest of this with no verify run at all.
    hb_write_state sess-1 3 10
    hb_state_addkey "iteration_started_at: $(date +%s)"
    hb_state_addkey 'max_iteration_seconds: 3'
    hb_state_addkey 'overrun: 1'
    hb_write_backlog ''
    hb_write_journal 3 10
    hb_write_plan 'sleep 4; exit 1'
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'CONVERGENCE REJECTED' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'exited 1' \
      && grep -q '^overrun: 0$' "$hb_state" && hb_end_clean; then
      pass "the hook's own Verify re-run is not billed to the iteration ceiling; the rejection is re-fed (HB-7)"
    else
      printf '%s\n' "$hb_out"
      cat "$hb_tmp/hb_err_cap.txt" 2>/dev/null
      fault "the hook billed its own Verify re-run to the iteration and ended the run before re-feeding the rejection"
    fi

    # P0-5 (P1-47): a Surface inventory row flip is progress to the stall
    # gate. The armed run whose inventory moved keeps going with the strike
    # cleared; the control with an identical inventory takes the second
    # strike and ends, proving the new signal did not fail open.
    {
      printf '# Backlog\n\n## Now\n'
      printf -- '- [ ] T1 (Low, docs, documentation): doc gap. Acceptance: grep.\n'
      printf '\n## Next\n\n## Later\n\n## Converged\n'
    } > "$hb_proj/BACKLOG.md"
    hb_p05_bl="$(awk '
      { sub(/\r$/, "") }
      /^## Now$/ { sec = "Now"; next }
      /^## Next$/ { sec = "Next"; next }
      /^## Later$/ { sec = "Later"; next }
      /^## / { sec = "" }
      sec != "" && /^- \[[ b]\]/ { print sec "|" $0 }
    ' "$hb_proj/BACKLOG.md" | cksum | tr ' \t' '--')"
    {
      printf '# Plan\n\n## Verify command\nCommand: true\n\n## Surface inventory\n'
      printf -- '- [x] rowA: swept at abc123 - probed\n- [ ] rowB: scope\n'
    } > "$hb_proj/PLAN.md"
    hb_p05_inv="$(awk '
      { sub(/\r$/, "") }
      /^## Surface inventory$/ { take = 1; next }
      /^## / { take = 0 }
      take && /^- \[[ xb]\]/ { print }
    ' "$hb_proj/PLAN.md" | cksum | tr ' \t' '--')"
    hb_write_state sess-1 3 10
    hb_state_addkey 'stall: 1'
    hb_state_addkey "last_backlog: $hb_p05_bl"
    hb_state_addkey 'last_inventory: stale-inventory-sig'
    hb_out="$(hb_run sess-1 'worked the task' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'STALL:' \
      && grep -q '^stall: 0$' "$hb_state" \
      && grep -q "^last_inventory: $hb_p05_inv\$" "$hb_state"; then
      pass "stop hook reads a Surface inventory row flip as progress, so a sweep-only iteration is not a stall"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook still reads a sweep-only iteration as flat, which forced runs to pair sweeps with unrelated Lows"
    fi

    hb_write_state sess-1 3 10
    hb_state_addkey 'stall: 1'
    hb_state_addkey "last_backlog: $hb_p05_bl"
    hb_state_addkey "last_inventory: $hb_p05_inv"
    hb_err="$(hb_run sess-1 'worked the task' '' 2>&1 1>/dev/null)"
    if [ ! -f "$hb_state" ] \
      && printf '%s' "$hb_err" | grep -qF 'ending the run as stalled'; then
      pass "stop hook still takes the second strike when neither the ledger nor the inventory moved"
    else
      printf '%s\n' "$hb_err"
      fault "stop hook's inventory signal failed open and disarmed the stall gate entirely"
    fi


    # ---------------------------------------------------------------------
    # 1.18.0: a number the engine derives is never typed, and a declaration's
    # verdict is readable from the tree.
    #
    # These fixtures build their own git project rather than inheriting
    # whatever the preceding blocks left in hb_proj: two of the three
    # mechanisms only run inside a work tree, and a fixture that silently
    # skipped the check it exists to prove would pass while proving nothing.
    # ---------------------------------------------------------------------
    hb_proj="$hb_tmp/proj1180"; hb_state="$hb_proj/.claude/jeffy-loop.local.md"
    mkdir -p "$hb_proj/.claude"
    hb_git() { git -C "$hb_proj" -c user.email=jeffy@test -c user.name=jeffy -c core.autocrlf=false "$@"; }
    hb_git init -q -b main
    hb_write_plan none
    hb_write_journal 1 3
    printf 'v1\n' > "$hb_proj/product.txt"
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null
    hb_git commit -qm base1180
    hb_c1="$(hb_git rev-parse HEAD)"

    # P1-66. The wrapper records the total its own green line reports, and a
    # Verify count cell that disagrees is named at the checkpoint and refused
    # at the declaration. qs spent a whole evaluator invocation on 1045 typed
    # against 1064 graded; the cost of the same mistake here is one line.
    hb_vc_dir="$hb_proj/.jeffy/metrics"
    mkdir -p "$hb_vc_dir"
    hb_write_plan_oracle 'echo "# pass 12"' 'unit tests' 'test host' > /dev/null 2>&1 || true
    printf '# Plan\n\n## Verify command\nCommand: echo "# pass 12"\nOracle class: unit tests\nEnvironment fingerprint: test host\nVerify summary pattern: # pass [0-9]+\nVerify count: 10\n\n## Surface inventory\n' > "$hb_proj/PLAN.md"
    printf '{"count": 12, "summary": "# pass 12", "head": "x", "ts": "t"}\n' > "$hb_vc_dir/verify-last.json"
    hb_write_state sess-1 1 3
    hb_write_backlog ''
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'VERIFY COUNT:' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'states 10' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'reported 12'; then
      pass "stop hook names a Verify count that disagrees with the wrapper's last green total (P1-66 notice)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook said nothing about a Verify count that disagrees with the measured total"
    fi
    # The same check refuses at a declaration under a rule's name; the notice
    # is its text alone.
    if printf '%s' "$hb_out" | jq -r '.reason' | grep -qF "VERIFY COUNT: PLAN.md's Verify count states 10" \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qE 'VERIFY COUNT: [a-z0-9]+(-[a-z0-9]+)+\|'; then
      pass "a checkpoint notice from a shared check carries no rule prefix"
    else
      printf '%s\n' "$hb_out"
      fault "a checkpoint notice from a shared check shows a rule prefix, or lost its text"
    fi
    rm -f "$hb_state"

    printf '# Plan\n\n## Verify command\nCommand: echo "# pass 12"\nOracle class: unit tests\nEnvironment fingerprint: test host\nVerify summary pattern: # pass [0-9]+\nVerify count: 12\n\n## Surface inventory\n' > "$hb_proj/PLAN.md"
    hb_write_state sess-1 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'VERIFY COUNT:'; then
      pass "stop hook stays silent when the Verify count equals the measured total (P1-66 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook emitted a VERIFY COUNT notice over an accurate cell"
    fi
    rm -f "$hb_state"

    # The absent cell is the pre-1.18.0 shape and every published tree carries
    # it; a form that refused there would refuse the whole corpus.
    printf '# Plan\n\n## Verify command\nCommand: echo "# pass 12"\nOracle class: unit tests\nEnvironment fingerprint: test host\n\n## Surface inventory\n' > "$hb_proj/PLAN.md"
    hb_write_state sess-1 1 3
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && ! printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'VERIFY COUNT:'; then
      pass "stop hook says nothing about a Verify count no PLAN.md declares (P1-66 legacy control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook emitted a VERIFY COUNT notice on a PLAN.md carrying no such cell"
    fi
    rm -f "$hb_state"
    rm -rf "$hb_vc_dir"

    # P1-65. A battery this run wrote, or whose README it edited, carries a
    # claims file whose lines are executable measurements. classnames drew
    # four gate REJECTs on README counts its own procedures contradicted,
    # three of them spelled in words the audit's grep never matched.
    hb_write_plan none
    mkdir -p "$hb_proj/.jeffy/probes/newbat"
    printf 'this battery reddens 7 of 22 checks\n' > "$hb_proj/.jeffy/probes/newbat/README.md"
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null; hb_git commit -qm claims1
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF 'carries no claims file'; then
      pass "stop hook refuses a declaration where a battery written this run records no claims (P1-65)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a declaration over a battery this run wrote with no claims file"
    fi
    rm -f "$hb_state"

    printf 'expect 7 of 22\n' > "$hb_proj/.jeffy/probes/newbat/claims"
    hb_git add -A >/dev/null; hb_git commit -qm claims3
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF 'which is neither'; then
      pass "stop hook refuses a claims file whose line is not a measurement (P1-65 form)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a malformed claims line"
    fi
    rm -f "$hb_state"

    # A shared check hands its rule's name back in front of its message, split
    # at the first pipe - and a claims line can hold one.
    printf 'foo | bar\n' > "$hb_proj/.jeffy/probes/newbat/claims"
    hb_git add -A >/dev/null; hb_git commit -qm claims-pipe
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "'foo | bar'" \
      && printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF '(rule claims-line-malformed)'; then
      pass "a shared check's message that holds a pipe is said whole and names its rule"
    else
      printf '%s\n' "$hb_out"
      fault "a shared check's message that holds a pipe was cut, or names no rule"
    fi
    rm -f "$hb_state"
    rm -rf "$hb_proj/.jeffy/probes/newbat"
    hb_git add -A >/dev/null; hb_git commit -qm claims4 >/dev/null

    # check-claims.sh itself: a claim that no longer reproduces is a MISMATCH
    # and a nonzero exit, and one that does is a MATCH. The discriminating
    # sabotage: the same battery, one wrong expected value.
    mkdir -p "$hb_proj/.jeffy/probes/cc"
    printf 'expect 7 :: echo 7\n' > "$hb_proj/.jeffy/probes/cc/claims"
    if bash skills/jeffy/hooks/lib/check-claims.sh "$hb_proj" >"$hb_tmp/cc.txt" 2>&1 \
      && grep -q '^MATCH cc: 7$' "$hb_tmp/cc.txt"; then
      pass "check-claims.sh reports a reproducing measurement as MATCH and exits 0"
    else
      cat "$hb_tmp/cc.txt"
      fault "check-claims.sh mishandled a claim that reproduces"
    fi
    printf 'expect 5 :: echo 7\n' > "$hb_proj/.jeffy/probes/cc/claims"
    if ! bash skills/jeffy/hooks/lib/check-claims.sh "$hb_proj" >"$hb_tmp/cc.txt" 2>&1 \
      && grep -q '^MISMATCH cc: expected 5 got 7$' "$hb_tmp/cc.txt"; then
      pass "check-claims.sh reports a measurement that no longer reproduces as MISMATCH and exits nonzero"
    else
      cat "$hb_tmp/cc.txt"
      fault "check-claims.sh did not catch a claim whose command disagrees with its recorded value"
    fi
    # LIBS-2: a claim whose command reads stdin must not swallow the rows after it.
    printf 'expect 1 :: cat >/dev/null; echo 1\nexpect 999 :: echo 1\n' > "$hb_proj/.jeffy/probes/cc/claims"
    if ! bash skills/jeffy/hooks/lib/check-claims.sh "$hb_proj" >"$hb_tmp/cc.txt" 2>&1 \
      && grep -q '^MISMATCH cc: expected 999 got 1$' "$hb_tmp/cc.txt" \
      && grep -q '^claims: 2 checked, 1 mismatched' "$hb_tmp/cc.txt"; then
      pass "check-claims.sh runs every claim with no stdin, so a stdin-reading claim cannot swallow the rows after it (LIBS-2)"
    else
      cat "$hb_tmp/cc.txt"
      fault "check-claims.sh let a stdin-reading claim eat the rest of its claims file"
    fi
    rm -rf "$hb_proj/.jeffy/probes/cc"
    hb_git add -A >/dev/null; hb_git commit -qm cc >/dev/null

    # ---------------------------------------------------------------------
    # 1.18.1: the wall ceiling degrades where its tool is absent. timeout(1)
    # is GNU coreutils; a stock macOS host ships none, and the 1.17.0 wrapper
    # returned that host's missing tool as the probe's own exit, 127. Nothing
    # had executed a command through the wrapper until 1.18.0's claims
    # fixture did, and it failed on every macOS run since the wrapper shipped.
    # ---------------------------------------------------------------------
    hb_rp="skills/jeffy/hooks/lib/run-probe.sh"
    hb_nopath="$hb_tmp/nopath"; mkdir -p "$hb_nopath"
    # An empty PATH is the portable way to make timeout(1) absent on a host
    # that has it: everything the wrapper itself needs is a bash builtin.
    hb_rp_out="$(PATH="$hb_nopath" "$BASH" "$hb_rp" echo 7 2>"$hb_tmp/rp.err")"; hb_rp_rc=$?
    if [ "$hb_rp_rc" -eq 0 ] && [ "$hb_rp_out" = "7" ] \
      && grep -qF 'wall ceiling unavailable' "$hb_tmp/rp.err"; then
      pass "run-probe.sh runs the probe and says so when no timeout(1) is on PATH, instead of exiting 127"
    else
      printf 'rc=%s out=[%s]\n' "$hb_rp_rc" "$hb_rp_out"; cat "$hb_tmp/rp.err"
      fault "run-probe.sh reported the host's missing timeout(1) as the probe's own exit"
    fi
    if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
      JEFFY_PROBE_TIMEOUT_S=1 "$BASH" "$hb_rp" sleep 5 >/dev/null 2>"$hb_tmp/rp2.err"; hb_rp_rc=$?
      if [ "$hb_rp_rc" -eq 124 ] && grep -qF 'exceeded the 1s wall ceiling' "$hb_tmp/rp2.err"; then
        pass "run-probe.sh still ends a probe at the wall ceiling where timeout(1) exists (control)"
      else
        printf 'rc=%s\n' "$hb_rp_rc"; cat "$hb_tmp/rp2.err"
        fault "run-probe.sh's wall ceiling stopped enforcing on a host that has timeout(1)"
      fi
      # The wall clock that names a 137 a timeout starts at the probe, not at
      # the user-manager capability check: a slow check (3s here) must not turn
      # a probe's own instant SIGKILL into a wall-ceiling timeout.
      hb_slowsr="$hb_tmp/slowsr"; mkdir -p "$hb_slowsr"
      printf '#!/bin/sh\nsleep 3\nexit 1\n' > "$hb_slowsr/systemd-run"; chmod +x "$hb_slowsr/systemd-run"
      # shellcheck disable=SC2016  # the probe, not this shell, expands $$
      PATH="$hb_slowsr:$PATH" JEFFY_PROBE_TIMEOUT_S=2 "$BASH" "$hb_rp" bash -c 'kill -9 $$' >/dev/null 2>"$hb_tmp/rp3.err"; hb_rp_rc=$?
      if [ "$hb_rp_rc" -eq 137 ] && ! grep -qF 'wall ceiling and was ended' "$hb_tmp/rp3.err"; then
        pass "run-probe.sh times the wall ceiling from the probe, not from the capability check"
      else
        printf 'rc=%s\n' "$hb_rp_rc"; cat "$hb_tmp/rp3.err"
        fault "run-probe.sh billed its capability check to the probe and named an instant SIGKILL a wall timeout"
      fi
      # J13: the same rule met from the other status. An exit code does not
      # name the ceiling that fired - systemd answers a scope it stops, a
      # MemoryMax kill among them, with SIGTERM, and GNU timeout answers a
      # SIGTERM with 124, which is also the status of its own expiry. So a
      # probe killed for memory 13 seconds in was announced as having exceeded
      # a 600s ceiling, which reads as a probe that cannot finish in bounded
      # time and sends the operator to make it faster when the remedy is more
      # memory. The elapsed-time guard the conversion above already read is now
      # read by the branch that makes the claim too. Driven on the status,
      # which is portable, rather than on a real OOM, which is not, and
      # asserted as the absence of the false claim, because the branch that
      # replaces it needs a user scope a CI runner may not have.
      JEFFY_PROBE_TIMEOUT_S=600 "$BASH" "$hb_rp" bash -c 'exit 124' >/dev/null 2>"$hb_tmp/rp4.err"; hb_rp_rc=$?
      if [ "$hb_rp_rc" -eq 124 ] && ! grep -qF 'wall ceiling and was ended' "$hb_tmp/rp4.err"; then
        pass "run-probe.sh does not announce a 124 arriving inside the wall ceiling as a wall-ceiling timeout"
      else
        printf 'rc=%s\n' "$hb_rp_rc"; cat "$hb_tmp/rp4.err"
        fault "run-probe.sh named a 124 that arrived well inside its wall ceiling a wall-ceiling timeout"
      fi
    else
      skip "run-probe.sh wall-ceiling control (no timeout(1) or gtimeout(1) on this host)"
    fi
    # A battery that compiles Python leaves __pycache__ in the tree and the
    # checkpoint's git add -A ships it: fast_float's converged tree carried
    # five .pyc files the receipt had to strip (P2-47). The wrapper exports
    # the guard for every probe, whatever the target's .gitignore says.
    # shellcheck disable=SC2016  # the probe, not this shell, expands the variable
    hb_rp_env="$("$BASH" "$hb_rp" bash -c 'printf %s "${PYTHONDONTWRITEBYTECODE:-unset}"' 2>/dev/null)"
    if [ "$hb_rp_env" = "1" ]; then
      pass "run-probe.sh runs every probe with PYTHONDONTWRITEBYTECODE=1 (P2-47)"
    else
      fault "run-probe.sh lets a Python probe write bytecode into the tree (PYTHONDONTWRITEBYTECODE is '$hb_rp_env')"
    fi

    # ---------------------------------------------------------------------
    # 1.18.2 (P1-67): a count a governance document states is an executable
    # claim. Four consecutive self-run gate REJECTs were one class - a count
    # stated in PLAN.md prose beside the command that derives it, stale, with
    # nothing executing that command. The mechanism is the run's own: a
    # COUNTS table `label|stated|command` that check-claims.sh executes as a
    # second source, prose that states a count only as `returns <count>`, and
    # a hook that refuses a declaration over a stated count the table does
    # not carry. A PLAN.md with no table is the pre-1.18.2 shape, passed in
    # silence.
    # ---------------------------------------------------------------------
    hb_cc="skills/jeffy/hooks/lib/check-claims.sh"
    hb_write_counts_plan() { # $1 prose line, $2... table rows (label|stated|command)
      {
        printf '# Plan\n\n## Verify command\nCommand: none\n\n## Surface inventory\n- [x] core: swept at abc1234 - all entry points probed\n\n## Method\n\n%s\n\n' "$1"
        shift
        if [ "$#" -gt 0 ]; then
          printf "  done <<'COUNTS'\n"
          for hb_row in "$@"; do printf '%s\n' "$hb_row"; done
          printf 'COUNTS\n'
        fi
      } > "$hb_proj/PLAN.md"
    }
    # F1: the tool. "seven skill paths" while the command returns eight was a
    # gate REJECT; here the same row is a MISMATCH and a nonzero exit.
    hb_write_counts_plan 'It returns 7 paths today.' 'skill-paths|7|echo 8'
    if ! bash "$hb_cc" "$hb_proj" >"$hb_tmp/cc.txt" 2>&1 \
      && grep -q '^MISMATCH PLAN:skill-paths: expected 7 got 8$' "$hb_tmp/cc.txt"; then
      pass "check-claims.sh reports a PLAN.md stated count its own command contradicts as MISMATCH and exits nonzero (P1-67)"
    else
      cat "$hb_tmp/cc.txt"
      fault "check-claims.sh did not read PLAN.md's Stated counts table, or passed a count its command contradicts"
    fi
    hb_write_counts_plan 'It returns 8 paths today.' 'skill-paths|8|echo 8' 'pdf-pages|32|echo unavailable:python3'
    if bash "$hb_cc" "$hb_proj" >"$hb_tmp/cc.txt" 2>&1 \
      && grep -q '^MATCH PLAN:skill-paths: 8$' "$hb_tmp/cc.txt" \
      && grep -q '^SKIP PLAN:pdf-pages: unavailable:python3$' "$hb_tmp/cc.txt"; then
      pass "check-claims.sh reports an agreeing PLAN.md row as MATCH and an unavailable-on-this-host row as SKIP, exit 0 (P1-67 control)"
    else
      cat "$hb_tmp/cc.txt"
      fault "check-claims.sh mishandled an agreeing or host-unavailable Stated counts row"
    fi
    # LIBS-2: a Stated counts row whose command reads stdin must not swallow
    # the rows after it.
    hb_write_counts_plan 'It returns 1 row today.' 'one|1|wc -l >/dev/null; echo 1' 'two|999|echo 2'
    if ! bash "$hb_cc" "$hb_proj" >"$hb_tmp/cc.txt" 2>&1 \
      && grep -q '^MATCH PLAN:one: 1$' "$hb_tmp/cc.txt" \
      && grep -q '^MISMATCH PLAN:two: expected 999 got 2$' "$hb_tmp/cc.txt"; then
      pass "check-claims.sh runs every Stated counts row with no stdin, so a stdin-reading row cannot swallow the rows after it (LIBS-2)"
    else
      cat "$hb_tmp/cc.txt"
      fault "check-claims.sh let a stdin-reading Stated counts row eat the rest of the table"
    fi
    # F2: the hook, declaration path. Prose states 48, the table derives 53.
    hb_write_counts_plan 'It returns 48 mechanisms today, re-derived by running it.' 'mechanisms|53|echo 53'
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null; hb_git commit -qm counts1
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "returns 48"; then
      pass "stop hook refuses a declaration over a stated count the Stated counts table does not carry (P1-67)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a declaration over 'returns 48' while the table carries only 53"
    fi
    rm -f "$hb_state"
    hb_write_counts_plan 'It returns 53 mechanisms today, re-derived by running it.' 'mechanisms|53|echo 53'
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null; hb_git commit -qm counts2
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "returns"; then
      pass "stop hook accepts a declaration whose every stated count the table carries (P1-67 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a declaration over a stated count the table does carry"
    fi
    rm -f "$hb_state"
    # Legacy: no table at all is the pre-1.18.2 shape; prose is not read.
    hb_write_counts_plan 'It returns 9 things and nobody tabled it.'
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null; hb_git commit -qm counts3
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "returns"; then
      pass "stop hook says nothing about stated counts in a PLAN.md that carries no table (P1-67 legacy control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook read prose counts on a PLAN.md with no Stated counts table"
    fi
    rm -f "$hb_state"
    # F3: a number word the locator recognises but cannot value is refused
    # by name, never passed in silence - the class X1 closed at fifty.
    hb_write_counts_plan 'It returns sixty sites, which this table cannot value.' 'sites|60|echo 60'
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null; hb_git commit -qm counts4
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "returns sixty"; then
      pass "stop hook refuses a stated count written as a number word it cannot value, by name (P1-67, X1's class)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook passed 'returns sixty' in silence"
    fi
    rm -f "$hb_state"
    # Zero is an exit status in prose ("the wrapper returns 0 on success"),
    # never a population; the self-run's own locator skipped it and the first
    # port of that locator did not, which the corpus replay caught on the
    # self-run's own board. Silent, with a table present, is the contract.
    hb_write_counts_plan 'On success the wrapper returns 0 and prints nothing.' 'mechanisms|53|echo 53'
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null; hb_git commit -qm counts5
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "returns"; then
      pass "stop hook reads 'returns 0' as an exit status, not a stated count (P1-67 control, caught by the corpus replay)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a declaration over 'returns 0', an exit status the table has no reason to carry"
    fi
    rm -f "$hb_state"

    # ---------------------------------------------------------------------
    # 1.18.3 (P1-68): a battery README states a measurement only as a claims
    # value. nanoid drew three gate REJECTs on numbers its own battery READMEs
    # stated in prose ("3 checks red" where the procedure reddens 4) while
    # the P1-65 form check saw a claims file and passed. The hook now derives
    # that every `x/y checks passed` phrase a touched README states is the
    # <value> of some claims line in that battery, and refuses the standalone
    # `N checks red` form as a count no command returns. Untouched READMEs
    # are outside it (the P1-65 scope), so the corpus is not refused by an
    # upgrade.
    # ---------------------------------------------------------------------
    hb_write_battery() { # $1 battery, $2 README body, $3 claims body
      mkdir -p "$hb_proj/.jeffy/probes/$1"
      printf '%s\n' "$2" > "$hb_proj/.jeffy/probes/$1/README.md"
      printf '%s\n' "$3" > "$hb_proj/.jeffy/probes/$1/claims"
    }
    hb_declare() { # commit the tree, then declare on HEAD with base_head = hb_c1
      hb_write_evaluator_artifact
      hb_git add -A >/dev/null; hb_git commit -qm "$1"
      hb_write_journal 1 3
      hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
      hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    }
    hb_write_plan none
    # shellcheck disable=SC2016
    hb_write_battery mbat '# mbat
## Observed failing
- with the guard removed: `mbat: 3/5 checks passed`, exit 1.' 'expect mbat: 5/5 checks passed :: echo "mbat: 5/5 checks passed"'
    hb_declare m1
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "checks passed"; then
      pass "stop hook accepts a declaration over a battery README measurement no claims line carries: nothing under .jeffy/ blocks a declaration (1.20.0, P1-69)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a declaration on a number in the loop's own battery README, the class that cost python-slugify its convergence"
    fi
    rm -f "$hb_state"
    # the same README at an ordinary checkpoint is named as a notice
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '' ''
    hb_out="$(hb_run sess-1 'still working' '')"
    if [ "$(printf '%s' "$hb_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'README MEASUREMENTS:' \
      && printf '%s' "$hb_out" | jq -r '.reason' | grep -qF 'mbat: 3/5 checks passed'; then
      pass "stop hook names a battery README measurement no claims line carries at the ordinary checkpoint (1.20.0 notice)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook did not name the README measurement mismatch at the checkpoint"
    fi
    rm -f "$hb_state"
    # shellcheck disable=SC2016
    hb_write_battery mbat '# mbat
## Observed failing
- with the guard removed: `mbat: 3/5 checks passed`, exit 1.' 'expect mbat: 5/5 checks passed :: echo "mbat: 5/5 checks passed"
expect mbat: 3/5 checks passed :: echo "mbat: 3/5 checks passed"'
    hb_declare m2
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "checks passed"; then
      pass "stop hook accepts a README measurement that is the value of a claims line in its battery (P1-68 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a README measurement its claims file carries verbatim"
    fi
    rm -f "$hb_state"
    hb_write_battery mbat '# mbat
## Observed failing
- with the guard removed: 2 checks red, exit 1.' 'expect mbat: 5/5 checks passed :: echo "mbat: 5/5 checks passed"'
    hb_declare m3
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "checks red"; then
      pass "stop hook accepts a declaration over the standalone 'N checks red' form in a battery README (1.20.0, P1-69: a notice, never a refusal)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a declaration on 'N checks red' prose under .jeffy/"
    fi
    rm -f "$hb_state"
    rm -rf "$hb_proj/.jeffy/probes/mbat"
    hb_git add -A >/dev/null; hb_git commit -qm m4 >/dev/null

    # ---------------------------------------------------------------------
    # 1.21.0 (P1-70): --lint derives the declaration checks and acts on
    # nothing. commons-cli lost two evaluator PASSes and python-slugify its
    # convergence to state-file forms this hook refuses, refusals the run
    # could have read for itself. Every fixture here is red against the
    # 1.20.0 hook by construction: that hook ignores its arguments, reads an
    # empty stdin, finds no session id, and exits 0 in silence.
    # ---------------------------------------------------------------------
    hb_lint() { # $1 project root; stdout+stderr captured, rc in hb_lint_rc
      # No cd: the hook takes the root as its argument, and $hb_hook is
      # repo-relative.
      hb_lint_out="$(bash "$hb_hook" --lint "$1" 2>&1 < /dev/null)"
      hb_lint_rc=$?
    }
    hb_metrics_n() { find "$hb_proj/.jeffy/metrics" -name '*.jsonl' -type f 2>/dev/null | wc -l | tr -d ' '; }
    rm -f "$hb_proj/verify-ran"
    hb_write_plan 'touch verify-ran'
    hb_write_evaluator_artifact
    hb_git add -A >/dev/null; hb_git commit -qm lint1 >/dev/null
    hb_write_journal 1 3
    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    hb_write_backlog '- [ ] T9 (Medium, runtime, correctness): open. Acceptance: x.' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_state_before="$(cksum < "$hb_state")"
    hb_metrics_before="$(hb_metrics_n)"
    # Turn records by line, across every run of the project: a record appended
    # to a file that already exists leaves the count of files where it was.
    hb_rec_n() { cat "$hb_proj"/.jeffy/metrics/*.jsonl 2>/dev/null | grep -c .; }
    hb_rec_before="$(hb_rec_n)"
    hb_fl_before="$(fl_n "$hb_proj")"
    hb_lint "$hb_proj"
    if [ "$hb_lint_rc" -eq 1 ] && printf '%s' "$hb_lint_out" | grep -qF 'would be refused' \
      && printf '%s' "$hb_lint_out" | grep -qF 'T9' && [ -f "$hb_state" ] \
      && [ "$(cksum < "$hb_state")" = "$hb_state_before" ]; then
      pass "stop hook --lint names the open Medium a declaration would be refused on and leaves the state file untouched (P1-70)"
    else
      printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
      fault "stop hook --lint did not name the refusal, or rewrote or removed the state file"
    fi
    if [ "$hb_lint_rc" -eq 1 ] && printf '%s' "$hb_lint_out" | grep -q '(rule backlog-open-high-medium)$' \
      && [ "$(fl_n "$hb_proj")" = "$((hb_fl_before + 1))" ] \
      && [ "$(fl_has "$hb_proj" "lint${fl_tab}backlog-open-high-medium")" -ge 1 ] \
      && [ "$(hb_rec_n)" = "$hb_rec_before" ]; then
      pass "lint appends a fire line on the lint path and still writes no turn record"
    else
      printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
      cat "$hb_proj"/.jeffy/metrics/*.fires.tsv 2>/dev/null
      fault "lint left no fire line on the lint path, named no rule, or wrote a turn record"
    fi
    hb_write_backlog '' "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
    hb_fl_before="$(fl_n "$hb_proj")"
    hb_lint "$hb_proj"
    if [ "$hb_lint_rc" -eq 0 ] && printf '%s' "$hb_lint_out" | grep -qF 'jeffy lint: clean' && [ -f "$hb_state" ]; then
      pass "stop hook --lint reports clean on a tree every declaration check passes (P1-70 control)"
    else
      printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
      fault "stop hook --lint did not report clean on a declarable tree"
    fi
    if [ "$(fl_n "$hb_proj")" = "$hb_fl_before" ]; then
      pass "a clean lint appends nothing (control)"
    else
      cat "$hb_proj"/.jeffy/metrics/*.fires.tsv 2>/dev/null
      fault "a clean lint appended a fire line"
    fi
    if [ ! -f "$hb_proj/verify-ran" ]; then
      pass "stop hook --lint never runs the Verify command (P1-70)"
    else
      fault "stop hook --lint executed the Verify command; a read-only pass ran the project's suite"
    fi
    if [ "$(hb_metrics_n)" = "$hb_metrics_before" ]; then
      pass "stop hook --lint writes no telemetry record (P1-70)"
    else
      fault "stop hook --lint wrote a metrics record for a turn end that never happened"
    fi

    # The one run ending that stated its rule and recorded nothing. The
    # hook resolves lib/ from its own directory, so a copy staged without it
    # takes the helper-missing branch - the shape a partial install leaves -
    # and that branch fires before the ordinary identity derivation below it
    # has run, so the log it names had no name. The fixture is rebuilt per
    # leg, because the first run deletes the state file and a second
    # observation through the same one measures a dead run.
    hb_hm() { # $1 hook to run; prints "<rule in stderr> <rule in block> <fire lines> <named log>"
      mkdir -p "$hb_proj/.jeffy/metrics"
      rm -f "$hb_proj"/.jeffy/metrics/*.fires.tsv
      hb_write_state sess-1 1 3
      hb_write_journal 1 3
      jq -n '{session_id: "sess-1", last_assistant_message: "still working",
        transcript_path: "", hook_event_name: "Stop"}' > "$hb_tmp/hm_stdin.json"
      CLAUDE_PROJECT_DIR="$hb_proj" bash "$1" < "$hb_tmp/hm_stdin.json" \
        > "$hb_tmp/hm_out.json" 2> "$hb_tmp/hm_err.txt"
      printf '%s %s %s %s' \
        "$(grep -c '(rule helper-missing)' "$hb_tmp/hm_err.txt")" \
        "$(jq -r '.reason // ""' "$hb_tmp/hm_out.json" 2>/dev/null | grep -c '(rule helper-missing)')" \
        "$(fl_n "$hb_proj")" \
        "$([ -f "$hb_proj/.jeffy/metrics/sess-1-000000.fires.tsv" ] && echo named || echo unnamed)"
    }
    mkdir -p "$hb_tmp/nolib" && cp "$hb_hook" "$hb_tmp/nolib/stop-hook.sh"
    hb_hm_fixed="$(hb_hm "$hb_tmp/nolib/stop-hook.sh")"
    hb_hm_fired="$(fl_has "$hb_proj" "end${fl_tab}helper-missing")"
    hb_hm_gone=absent; [ -f "$hb_state" ] && hb_hm_gone=present
    # The sabotage: the identity derivation in that branch replaced by a
    # no-op, which is the earlier shape - the rule is still stated and the log
    # still has nowhere to go. A deletion would empty nothing here, but the
    # substitution keeps the branch's shape identical either way.
    mkdir -p "$hb_tmp/nolib-sab"
    sed 's|^  jeffy_run_ids$|  :|' "$hb_hook" > "$hb_tmp/nolib-sab/stop-hook.sh"
    hb_hm_parses=no; bash -n "$hb_tmp/nolib-sab/stop-hook.sh" 2>/dev/null && hb_hm_parses=yes
    hb_hm_differs=no; cmp -s "$hb_hook" "$hb_tmp/nolib-sab/stop-hook.sh" || hb_hm_differs=yes
    hb_hm_sab="$(hb_hm "$hb_tmp/nolib-sab/stop-hook.sh")"
    if [ "$hb_hm_fixed" = "1 1 1 named" ] && [ "$hb_hm_fired" = 1 ] && [ "$hb_hm_gone" = absent ]; then
      pass "a run ended by a missing helper names its rule in stderr and in its block, and appends one fire line to the log its own run id names"
    else
      printf 'fixed=[%s] fired=%s state=%s\n' "$hb_hm_fixed" "$hb_hm_fired" "$hb_hm_gone"
      cat "$hb_tmp/hm_err.txt" 2>/dev/null
      fault "a run ended by a missing helper left no fire line, named no rule, or kept its state file"
    fi
    if [ "$hb_hm_parses" = yes ] && [ "$hb_hm_differs" = yes ] && [ "$hb_hm_sab" = "1 1 0 unnamed" ]; then
      pass "and that fire line rests on the identity derivation in that branch: without it the rule is still stated and nothing is recorded (sabotage proof)"
    else
      printf 'parses=%s differs=%s sabotaged=[%s]\n' "$hb_hm_parses" "$hb_hm_differs" "$hb_hm_sab"
      fault "the missing-helper fire line does not rest on the identity derivation, or the sabotage did not land"
    fi
    rm -rf "$hb_tmp/nolib" "$hb_tmp/nolib-sab"
    rm -f "$hb_proj"/.jeffy/metrics/*.fires.tsv
    # The second ending this release could provoke, and the one that pins
    # the fire log's iteration field. A state file whose iteration is not a
    # decimal is exactly the state in which the iteration cannot be read, so
    # the field falls to 0 rather than carrying the unreadable value into a
    # log whose schema is four tab-separated fields.
    hb_write_state_extra sess-1 x 3
    hb_hm_mal_before="$(fl_n "$hb_proj")"
    hb_out="$(hb_run sess-1 'still working' '' 2>"$hb_tmp/hb_err.txt")"
    hb_hm_mal_line="$(cat "$hb_proj"/.jeffy/metrics/*.fires.tsv 2>/dev/null | tail -n 1 | cut -f2,3,4)"
    if [ -z "$hb_out" ] && grep -qF '(rule state-file-malformed)' "$hb_tmp/hb_err.txt" \
      && [ "$(fl_n "$hb_proj")" = "$((hb_hm_mal_before + 1))" ] \
      && [ "$hb_hm_mal_line" = "$(printf '0\tend\tstate-file-malformed')" ]; then
      pass "a run ended by a malformed state file names its rule and fires it with the iteration field at 0, the value it could not read"
    else
      printf 'out=[%s] line=[%s]\n' "$hb_out" "$hb_hm_mal_line"
      cat "$hb_tmp/hb_err.txt" 2>/dev/null
      fault "a run ended by a malformed state file left no fire line, named no rule, or wrote a non-decimal iteration"
    fi
    rm -f "$hb_proj"/.jeffy/metrics/*.fires.tsv

    # K5: lint runs before the declaring iteration appends its certified line,
    # so on a project that has converged before, the latest line is the
    # previous run's and every product change this run made reads here as an
    # uncertified tree - true when lint runs, false once the declaration
    # appends a line naming its own checkpoint. The hunt path already reported
    # that shape as pending while the standard path refused it, and the
    # iteration prompt tells a run to repair whatever lint prints: a refusal
    # nothing can repair, whose cheapest resolution was editing a line the
    # template declares un-editable and this hook admits it cannot detect.
    printf 'v2\n' > "$hb_proj/product.txt"
    hb_git add -A >/dev/null; hb_git commit -qm k5prod >/dev/null
    hb_write_journal 1 3
    hb_write_backlog '' "Converged: $hb_c1 - 2026-01-01"
    hb_write_state_extra sess-1 1 3 "base_head: $(hb_git rev-parse HEAD)"
    hb_lint "$hb_proj"
    if [ "$hb_lint_rc" -eq 0 ] \
      && printf '%s' "$hb_lint_out" | grep -qF 'clean apart from the close itself' \
      && printf '%s' "$hb_lint_out" | grep -qF "still names $hb_c1" \
      && printf '%s' "$hb_lint_out" | grep -qF 'product.txt has changed since it'; then
      pass "stop hook --lint reports a prior run's Converged line as pending rather than refusing the tree this run changed (K5)"
    else
      printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
      fault "stop hook --lint refused a declaration over a Converged line the declaring iteration supersedes"
    fi
    # The declaration itself is untouched: the exemption is lint's alone, so
    # the same tree is still refused where it counts.
    hb_out="$(hb_run sess-1 'Run report. <promise>JEFFY CONVERGED</promise>' '')"
    if printf '%s' "$hb_out" | jq -r '.reason // ""' | grep -qF 'product path product.txt changed after the Converged hash'; then
      pass "the declaration path still refuses the tree lint reported pending (K5 control)"
    else
      printf '%s\n' "$hb_out"
      fault "the K5 lint exemption reached the declaration path and weakened the certified-tree test"
    fi
    # Sabotage proof: neuter the predating-line test and the refusal returns,
    # so the arm above rests on the guard rather than on the fixture.
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    hb_k5_n="$(grep -cF -- 'cert_prev=1' "$hb_hook")"
    if [ "$hb_k5_n" = "1" ]; then
      mkdir -p "$hb_tmp/lib" && cp skills/jeffy/hooks/lib/*.sh "$hb_tmp/lib/"
      # shellcheck disable=SC2016  # both fragments are hook source, matched literally
      awk -v a='cert_prev=1' -v b='cert_prev=0' \
        '{ i = index($0, a); if (i) $0 = substr($0, 1, i - 1) b substr($0, i + length(a)) } { print }' \
        "$hb_hook" > "$hb_tmp/k5_sab.sh"
      hb_k5_out="$(bash "$hb_tmp/k5_sab.sh" --lint "$hb_proj" 2>&1 < /dev/null)"
      if printf '%s' "$hb_k5_out" | grep -qF 'would be refused'; then
        pass "sabotage proof: the pending report rests on the predating-line test (K5)"
      else
        printf '%s\n' "$hb_k5_out"
        fault "sabotage proof: neutering the predating-line test left lint pending, so the arm is not testing it"
      fi
    else
      fault "sabotage proof for the K5 pending report could not be built: cert_prev=1 occurs $hb_k5_n times, not once"
    fi

    # T1: K5's predating-line test is an ancestry test, so it cannot see the
    # prior line a release squash leaves behind - that hash is an ancestor of
    # nothing in this history and the test answers no for the very shape it
    # must catch. The reachability arm above it then refused, and the repair it
    # names is unavailable whenever the squash changed the tree, because the
    # repoint arms require both commits to carry the same tree. So lint sent a
    # run to an impossible repair and the cheapest way out was editing a line
    # the template declares un-editable. The predicate is shared by both arms
    # now, and this drives the orphaned half of it.
    # The orphan is built on a deleted branch rather than by resetting the
    # fixture: the commit resolves, is reachable from nothing, and carries a
    # tree of its own, which is the state a squash-merge, a rebase or an amend
    # leaves a real Converged line in - and the main history is untouched for
    # the scenarios after this one.
    hb_git checkout -q -b hb-t1-orphan
    printf 'orphan\n' > "$hb_proj/orphan.txt"
    hb_git add -A >/dev/null; hb_git commit -qm t1orphan >/dev/null
    hb_t1_orphan="$(hb_git rev-parse HEAD)"
    hb_git checkout -q - >/dev/null 2>&1
    hb_git branch -q -D hb-t1-orphan >/dev/null 2>&1
    rm -f "$hb_proj/orphan.txt"
    hb_t1_ok=1
    hb_git merge-base --is-ancestor "$hb_t1_orphan" HEAD 2>/dev/null \
      && { hb_t1_ok=0; printf 'fixture: the orphan is still reachable\n'; }
    hb_git rev-parse --verify --quiet "$hb_t1_orphan^{commit}" >/dev/null 2>&1 \
      || { hb_t1_ok=0; printf 'fixture: the orphan does not resolve\n'; }
    [ "$(hb_git rev-parse "$hb_t1_orphan^{tree}")" = "$(hb_git rev-parse 'HEAD^{tree}')" ] \
      && { hb_t1_ok=0; printf 'fixture: the trees match, so a repoint would be legal and the refusal repairable\n'; }
    if [ "$hb_t1_ok" = 1 ]; then
      hb_write_journal 1 3
      hb_write_backlog '' "Converged: $hb_t1_orphan - 2026-01-01"
      hb_write_state_extra sess-1 1 3 "base_head: $(hb_git rev-parse HEAD)"
      hb_lint "$hb_proj"
      if [ "$hb_lint_rc" -eq 0 ] \
        && printf '%s' "$hb_lint_out" | grep -qF 'clean apart from the close itself' \
        && printf '%s' "$hb_lint_out" | grep -qF "still names $hb_t1_orphan" \
        && printf '%s' "$hb_lint_out" | grep -qF 'cannot be one this run wrote' \
        && ! printf '%s' "$hb_lint_out" | grep -qF 'resolves but is not reachable from HEAD' \
        && ! printf '%s' "$hb_lint_out" | grep -qF 'changed after the Converged hash' \
        && ! printf '%s' "$hb_lint_out" | grep -qF 'predates the Converged hash'; then
        pass "stop hook --lint reports a prior run's orphaned Converged line as pending, on none of the three arms of the shared predicate (T1)"
      else
        printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
        fault "stop hook --lint refused a declaration over an orphaned Converged line the declaring iteration supersedes"
      fi
      # Control: lint's exemption never reaches the declaration, which still
      # refuses an orphaned certified hash exactly as it did before T1.
      hb_out="$(hb_run sess-1 'Run report. <promise>JEFFY CONVERGED</promise>' '')"
      if printf '%s' "$hb_out" | jq -r '.reason // ""' \
        | grep -qF 'resolves but is not reachable from HEAD'; then
        pass "the declaration path still refuses an orphaned Converged hash (T1 control)"
      else
        printf '%s\n' "$hb_out"
        fault "the T1 lint exemption reached the declaration path and weakened the reachability test"
      fi
      # Sabotage proof: the shared predicate is what holds the pending report
      # up, on this arm as on K5's, so neutering it restores this arm's own
      # refusal rather than some later one.
      if [ "$hb_k5_n" = "1" ]; then
        mkdir -p "$hb_tmp/lib" && cp skills/jeffy/hooks/lib/*.sh "$hb_tmp/lib/"
        # shellcheck disable=SC2016  # both fragments are hook source, matched literally
        awk -v a='cert_prev=1' -v b='cert_prev=0' \
          '{ i = index($0, a); if (i) $0 = substr($0, 1, i - 1) b substr($0, i + length(a)) } { print }' \
          "$hb_hook" > "$hb_tmp/t1_sab.sh"
        hb_t1_out="$(bash "$hb_tmp/t1_sab.sh" --lint "$hb_proj" 2>&1 < /dev/null)"
        if printf '%s' "$hb_t1_out" | grep -qF 'resolves but is not reachable from HEAD'; then
          pass "sabotage proof: the orphaned-line pending report rests on the shared predicate (T1)"
        else
          printf '%s\n' "$hb_t1_out"
          fault "sabotage proof: neutering the shared predicate left the orphaned line pending, so the arm is not testing it"
        fi
      else
        fault "sabotage proof for the T1 pending report could not be built: cert_prev=1 occurs $hb_k5_n times, not once"
      fi
    else
      fault "the T1 orphaned-Converged-line fixture could not be built, so neither arm of the shared predicate was driven"
    fi

    hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
    # P2-54 (BT-1): the prompt runs lint before the gate and before the
    # Converged line; both are pending there, and a later refusal is still named.
    printf '# Journal\n\n## iter 1/3 | sess-1-000000 | 2026-01-01 | T1 | done\n\nTask: t.\n' > "$hb_proj/JOURNAL.md"
    hb_write_backlog '' ''
    printf '\n## Declined\n\n- D1: not worth fixing, exotic input\n' >> "$hb_proj/BACKLOG.md"
    hb_lint "$hb_proj"
    if [ "$hb_lint_rc" -eq 1 ] && printf '%s' "$hb_lint_out" | grep -qF 'a Declined entry carries no recorded derivation'; then
      pass "stop hook --lint names a refusal behind the pending Converged line (P2-54)"
    else
      printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
      fault "stop hook --lint stopped at the Converged line the prompt has not let the run write yet"
    fi
    hb_write_plan 'make test | tail -n 5'
    hb_write_backlog '' ''
    hb_lint "$hb_proj"
    if [ "$hb_lint_rc" -eq 1 ] && printf '%s' "$hb_lint_out" | grep -qF 'ends in tail'; then
      pass "stop hook --lint names a Verify command refusal behind the pending evaluator verdict (P2-54)"
    else
      printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
      fault "stop hook --lint stopped at the evaluator verdict the gate has not returned yet"
    fi
    hb_write_plan 'touch verify-ran'
    hb_lint "$hb_proj"
    if [ "$hb_lint_rc" -eq 0 ] && printf '%s' "$hb_lint_out" | grep -qF 'clean apart from the close itself' \
      && printf '%s' "$hb_lint_out" | grep -qF 'Converged section of BACKLOG.md does not name a commit yet' \
      && printf '%s' "$hb_lint_out" | grep -qF 'no Evaluator verdict yet' \
      && printf '%s' "$hb_lint_out" | grep -qF "the gate's verdict and the Converged line are what supply it"; then
      pass "stop hook --lint reports the pre-gate tree as pending, not refused (P2-54 control)"
    else
      printf 'rc=%s\n%s\n' "$hb_lint_rc" "$hb_lint_out"
      fault "stop hook --lint refused the pre-gate shape the prompt runs it on"
    fi
    hb_write_journal 1 3
    rm -f "$hb_state" "$hb_proj/verify-ran"
    hb_write_plan none
    hb_git add -A >/dev/null; hb_git commit -qm lint2 >/dev/null

    # ---------------------------------------------------------------------
    # 1.19.0: the severity ceiling by class. A High or Medium names what a
    # user of the shipped product meets: a task of class test or dev-tooling
    # is Low always, and a High or Medium of class docs or build-ci states
    # its Consequence on the line. Derived from the BACKLOG.md task lines
    # this run added since its base commit; carried lines are outside it.
    # ---------------------------------------------------------------------
    hb_declare_with_task() { # $1 commit label, $2 task line to file this run
      hb_write_evaluator_artifact
      hb_git add -A >/dev/null; hb_git commit -qm "$1"
      hb_write_journal 1 3
      hb_write_state_extra sess-1 1 3 "base_head: $hb_c1"
      hb_write_backlog "$2" "Converged: $(hb_git rev-parse HEAD) - 2026-01-01"
      hb_out="$(hb_run sess-1 'done <promise>JEFFY CONVERGED</promise>' '')"
    }
    hb_write_plan none
    hb_declare_with_task s1 '- [x] T1 (Medium, test, testing): the suite has no case for the empty input. Acceptance: a test exists.'
    if printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "task T1 is scored High or Medium with class test"; then
      pass "stop hook refuses a declaration over a Medium of class test filed this run (1.19.0 severity ceiling by class)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a test-class Medium, which a user of the shipped product never meets"
    fi
    rm -f "$hb_state"
    hb_declare_with_task s2 '- [x] D1 (Medium, docs, documentation): the README documents a flag the CLI does not accept. Acceptance: the README names only accepted flags.'
    if printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "task D1 is scored High or Medium with class docs and states no Consequence"; then
      pass "stop hook refuses a docs-class Medium filed this run that states no Consequence (1.19.0)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook accepted a docs-class Medium with no Consequence stated"
    fi
    rm -f "$hb_state"
    hb_declare_with_task s3 '- [x] D2 (Medium, docs, documentation): the README documents a flag the CLI does not accept. Consequence: a user following the README gets a usage error. Acceptance: the README names only accepted flags.'
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "severity ceiling"; then
      pass "stop hook accepts a docs-class Medium that states its Consequence (1.19.0 control)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a docs-class Medium that states what a user meets"
    fi
    rm -f "$hb_state"
    hb_declare_with_task s4 '- [x] R1 (Medium, runtime, correctness): parse() returns null for a trailing comma. Acceptance: node -e test exits 0.'
    if [ ! -f "$hb_state" ] && ! printf '%s' "$hb_out" | jq -r '.reason' 2>/dev/null | grep -qF "severity ceiling"; then
      pass "stop hook accepts a runtime-class Medium with no Consequence field (1.19.0 control: the ceiling is by class)"
    else
      printf '%s\n' "$hb_out"
      fault "stop hook refused a runtime Medium, which the ceiling never touches"
    fi
    rm -f "$hb_state"
    hb_write_backlog '' ''
    hb_git add -A >/dev/null; hb_git commit -qm s5 >/dev/null

    # 1.22.0 (P0-11): High-hunt mode. A state file carrying `mode: highs`
    # takes the hunt paths: a ledger of Highs only, a close certified by the
    # last AUDIT entry's checkpoint and a Hunted line rather than by an
    # evaluator PASS and a Converged line, no sweep arithmetic and no closing
    # extension; the standard fixtures above are the proof that a state file
    # without the key is untouched. Each fixture builds on one git sandbox of
    # its own, and each fail-closed refusal carries a sabotage proof: the one
    # line of the hook that makes the check is dropped in a copy, and the
    # fixture has to go red against that copy.
    hh_proj="$hb_tmp/hunt"
    mkdir -p "$hh_proj/.claude"
    hh_git() { git -C "$hh_proj" -c user.email=jeffy@test -c user.name=jeffy -c core.autocrlf=false "$@"; }
    hh_git init -q >/dev/null 2>&1; hh_git commit -q --allow-empty -m init >/dev/null 2>&1
    hh_state="$hh_proj/.claude/jeffy-loop.local.md"
    hh_write_state() { # $1 iteration, $2 max, $3 "highs" for a hunt state file, empty for standard
      {
        printf -- '---\nsession_id: sess-1\niteration: %s\nmax_iterations: %s\nprompt_path: %s\nfocus:\n' "$1" "$2" "$hb_tmp/prompt.txt"
        if [ "${3:-}" = highs ]; then printf 'completion_promise: JEFFY HUNT COMPLETE\nmode: highs\n'; else printf 'completion_promise: JEFFY CONVERGED\n'; fi
        printf 'started_at: 2026-01-01T00:00:00Z\n---\nJeffy loop state.\n'
      } > "$hh_state"
    }
    hh_plan() { printf '# Plan\n\n## Verify command\nCommand: %s\n\n## Surface inventory\n- [ ] core: everything\n' "$1" > "$hh_proj/PLAN.md"; }
    hh_backlog() { # $1 Now line or empty, $2 Hunted line or empty
      { printf '# Backlog\n\n## Now\n\n'; [ -n "${1:-}" ] && printf '%s\n' "$1"; printf '\n## Proposed\n\n## Declined\n\n## Hunted\n\n'; [ -n "${2:-}" ] && printf '%s\n' "$2"; } > "$hh_proj/BACKLOG.md"
    }
    hh_journal() { # $1... heading:::body
      { printf '# Journal\n'; for hh_e in "$@"; do printf '\n%s\n\n%s\n' "${hh_e%%:::*}" "${hh_e#*:::}"; done; } > "$hh_proj/JOURNAL.md"
    }
    hh_run() { # $1 hook path, $2 last assistant message
      jq -n --arg lam "$2" '{session_id: "sess-1", last_assistant_message: $lam, transcript_path: "", hook_event_name: "Stop"}' > "$hb_tmp/hh_stdin.json"
      CLAUDE_PROJECT_DIR="$hh_proj" bash "$1" < "$hb_tmp/hh_stdin.json" 2>"$hb_tmp/hh_err.txt"
    }
    hh_reason() { printf '%s' "$hh_out" | jq -r '.reason' 2>/dev/null; }
    hh_decl='done <promise>JEFFY HUNT COMPLETE</promise>'
    # A sabotaged copy of the hook: the exact fragment $1, which must occur on
    # exactly one line, replaced by $2. Literal match through awk index(),
    # never a regex, and the fragments carry no backslash (check S).
    hh_sabotage() {
      hh_n="$(grep -cF -- "$1" "$hb_hook")"
      if [ "$hh_n" != "1" ]; then echo "  sabotage fragment occurs $hh_n times, not once: $1"; return 1; fi
      awk -v a="$1" -v b="$2" '{ i = index($0, a); if (i) $0 = substr($0, 1, i - 1) b substr($0, i + length(a)) } { print }' "$hb_hook" > "$hb_tmp/hh_sab.sh"
      # The copy sources its lib from beside itself; without one it ends at the
      # missing-lib arm before any sabotaged line runs, and every proof passes.
      mkdir -p "$hb_tmp/lib" && cp skills/jeffy/hooks/lib/*.sh "$hb_tmp/lib/"
    }

    # 1. the hunt re-feed: mode and open Highs stated, the last audit named,
    #    the no-High note, and none of the map arithmetic; at max the run ends
    #    with no extension granted.
    hh_plan true; hh_backlog '' ''
    hh_journal '## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Checkpoint: none'
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m c1 >/dev/null 2>&1
    hh_write_state 2 5 highs
    hh_out="$(hh_run "$hb_hook" 'still working')"
    if [ "$(printf '%s' "$hh_out" | jq -r '.decision' 2>/dev/null)" = "block" ] \
      && hh_reason | grep -qF 'mode High-hunt' && hh_reason | grep -qF 'open Highs 0' \
      && hh_reason | grep -qF 'last audit iteration 2' && hh_reason | grep -qF 'No High is open: run the fresh full audit' \
      && ! hh_reason | grep -qF 'Sweep arithmetic' && ! hh_reason | grep -qF 'unswept rows' \
      && ! grep -q '^rows_history:' "$hh_state" && grep -q '^iteration: 3$' "$hh_state"; then
      pass "hunt re-feed states the mode, open Highs and last audit, carries the no-High note, and no sweep arithmetic or rows_history (1.22.0)"
    else
      printf '%s\n' "$hh_out"
      fault "hunt re-feed carries the wrong run state"
    fi
    hh_write_state 5 5 highs
    hh_out="$(hh_run "$hb_hook" 'still working')"
    if [ -z "$hh_out" ] && [ ! -f "$hh_state" ] && ! grep -qi 'extension' "$hb_tmp/hh_err.txt"; then
      pass "hunt at budget ends the run and grants no closing extension (1.22.0)"
    else
      printf '%s\n' "$hh_out"
      fault "hunt at budget re-fed or granted a closing extension"
    fi

    # 1b. J18: the figure the re-feed states and the note it turns on are the
    #     hunt gate's own ledger test, not the count of Highs a run could work.
    #     Before this the two disagreed and one turn's output both refused the
    #     close naming a line and said no High was open and to close - two ways
    #     in, a blocked High and an open Medium, one per arm here.
    hh_backlog '- [b] H1 (High, runtime, correctness): wrong. Acceptance: x.' ''
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m c1b >/dev/null 2>&1
    hh_write_state 2 5 highs
    hh_out="$(hh_run "$hb_hook" 'still working')"
    if hh_reason | grep -qF 'open Highs 1' \
      && ! hh_reason | grep -qF 'No High is open: run the fresh full audit' \
      && hh_reason | grep -qF 'refused all the same'; then
      pass "hunt re-feed counts a blocked High as open and withholds the close-now note (J18)"
    else
      printf '%s\n' "$hh_out"
      fault "hunt re-feed read a blocked High as no open High"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'open Highs ${open_hunt_high:-unknown}' 'open Highs ${open_high:-unknown}'; then
      hh_write_state 2 5 highs
      hh_out="$(hh_run "$hb_tmp/hh_sab.sh" 'still working')"
      if hh_reason | grep -qF 'open Highs 1'; then
        fault "sabotage proof: the figure read off open_high still reported 1, so the arm is not testing it"
      else
        pass "sabotage proof: the hunt open-High figure rests on the gate's own count (J18)"
      fi
    else
      fault "sabotage proof for the hunt open-High figure could not be built"
    fi
    hh_backlog '- [ ] M1 (Medium, runtime): edge. Acceptance: x.' ''
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m c1c >/dev/null 2>&1
    hh_write_state 2 5 highs
    hh_out="$(hh_run "$hb_hook" 'still working')"
    if hh_reason | grep -qF 'open Highs 0' \
      && ! hh_reason | grep -qF 'No High is open: run the fresh full audit' \
      && hh_reason | grep -qF 'refused all the same'; then
      pass "hunt re-feed withholds the close-now note while any non-High line is open (J18)"
    else
      printf '%s\n' "$hh_out"
      fault "hunt re-feed told a run with an open Medium to close the hunt"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'if [ "$open_hunt_block" = "0" ]; then' 'if [ "$open_high" = "0" ]; then'; then
      hh_write_state 2 5 highs
      hh_out="$(hh_run "$hb_tmp/hh_sab.sh" 'still working')"
      if hh_reason | grep -qF 'No High is open: run the fresh full audit'; then
        pass "sabotage proof: the close-now note rests on the gate's own ledger test (J18)"
      else
        fault "sabotage proof: gating the note on open_high left it silent over an open Medium, so the arm is not testing it"
      fi
    else
      fault "sabotage proof for the hunt close-now note could not be built"
    fi
    hh_backlog '' ''
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m c1d >/dev/null 2>&1

    # 2. the accepted close: Now empty, the last AUDIT entry's Checkpoint
    #    resolves to the commit the Hunted line names, loop state only since.
    hh_h1="$(hh_git rev-parse HEAD)"
    hh_journal "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $hh_h1"
    hh_backlog '' "Hunted: $hh_h1 - 2026-01-01 - 0 Highs closed"
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m bookkeeping >/dev/null 2>&1
    hh_write_state 2 5 highs
    hh_out="$(hh_run "$hb_hook" "$hh_decl")"
    if [ -z "$hh_out" ] && [ ! -f "$hh_state" ] && ! grep -q 'ending the run' "$hb_tmp/hh_err.txt" \
      && grep -q '"mode":"highs"' "$hh_proj/.jeffy/metrics/sess-1-000000.jsonl" \
      && tail -n 1 "$hh_proj/.jeffy/metrics/sess-1-000000.jsonl" | grep -q '"verdict":"accepted"'; then
      pass "stop hook accepts a hunt close: Hunted names the audited commit, loop state only since, metrics record mode highs and the accepted verdict (1.22.0)"
    else
      printf '%s\n' "$hh_out"; tail -n 1 "$hb_tmp/hh_err.txt"
      fault "stop hook refused a legitimate hunt close"
    fi
    hh_close_case() { # $1 hook path; runs the declaration over the current sandbox at iteration 2 of 5
      hh_write_state 2 5 highs
      hh_out="$(hh_run "$1" "$hh_decl")"
    }
    hh_refused_with() { # $1 text the reason must carry
      [ "$(printf '%s' "$hh_out" | jq -r '.decision' 2>/dev/null)" = "block" ] && hh_reason | grep -qF 'HUNT CLOSE REJECTED' && hh_reason | grep -qF -- "$1"
    }

    # 3. an open High blocks, with a sabotage proof.
    hh_backlog '- [ ] H1 (High, runtime, correctness): wrong. Acceptance: x.' "Hunted: $hh_h1 - 2026-01-01 - 0 Highs closed"
    hh_close_case "$hb_hook"
    if hh_refused_with 'open High or Medium tasks'; then
      pass "stop hook refuses a hunt close over an open High (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close over an open High"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'elif [ -n "$open_blocking" ]; then' 'elif false; then'; then
      hh_close_case "$hb_tmp/hh_sab.sh"
      if hh_refused_with 'open High or Medium tasks'; then
        fault "sabotage proof: dropping the open-task branch left the open-High refusal standing, so the fixture is not testing that branch"
      else
        pass "sabotage proof: the open-High refusal rests on the open-task branch (1.22.0)"
      fi
    else
      fault "sabotage proof for the open-High refusal could not be built"
    fi
    rm -f "$hh_state"
    # 1.27.0: a blocked High blocks as an open High, not as a line that is not one.
    hh_backlog '- [b] H1 (High, runtime, correctness): blocked on a decision' "Hunted: $hh_h1 - 2026-01-01 - 0 Highs closed"
    hh_close_case "$hb_hook"
    if hh_refused_with 'open High or Medium tasks' && hh_reason | grep -qF 'H1 (High' && ! hh_reason | grep -qF 'carries Highs only'; then
      pass "stop hook refuses a hunt close over a blocked High as an open High"
    else
      printf '%s\n' "$hh_out"; fault "stop hook did not refuse a hunt close over a blocked High as an open High"
    fi
    rm -f "$hh_state"

    # 4. a Medium or Low line is refused by name: a hunt ledger carries
    #    Highs only, and nothing is carried.
    hh_backlog '- [ ] M1 (Medium, docs, documentation): meh. Acceptance: x.' "Hunted: $hh_h1 - 2026-01-01 - 0 Highs closed"
    hh_close_case "$hb_hook"
    if hh_refused_with 'a hunt ledger carries Highs only' && hh_reason | grep -qF 'M1 (Medium'; then
      pass "stop hook refuses a hunt close over a Medium line, naming it (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook did not refuse a Medium line on a hunt ledger"
    fi
    hh_backlog '- [ ] L1 (Low, docs, documentation): meh. Acceptance: x.' "Hunted: $hh_h1 - 2026-01-01 - 0 Highs closed"
    hh_close_case "$hb_hook"
    if hh_refused_with 'a hunt ledger carries Highs only' && hh_reason | grep -qF 'L1 (Low'; then
      pass "stop hook refuses a hunt close over a Low line too: a hunt carries nothing (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook carried a Low on a hunt ledger"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'elif [ "$hunt" = 1 ] && [ -n "$hunt_nonhigh" ]; then' 'elif false; then'; then
      hh_close_case "$hb_tmp/hh_sab.sh"
      if hh_refused_with 'a hunt ledger carries Highs only'; then
        fault "sabotage proof: dropping the Highs-only branch left its refusal standing"
      else
        pass "sabotage proof: the Highs-only refusal rests on its own branch (1.22.0)"
      fi
    else
      fault "sabotage proof for the Highs-only refusal could not be built"
    fi
    rm -f "$hh_state"

    # 5. a product path changed after the last AUDIT entry's checkpoint.
    hh_backlog '' "Hunted: $hh_h1 - 2026-01-01 - 0 Highs closed"
    printf 'x\n' > "$hh_proj/src.txt"; hh_git add -A >/dev/null 2>&1; hh_git commit -q -m fix >/dev/null 2>&1
    hh_close_case "$hb_hook"
    if hh_refused_with 'product path src.txt changed after the last AUDIT entry'; then
      pass "stop hook refuses a hunt close when a product path changed after the last audit's checkpoint (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close over a tree the last audit never saw"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'if [ -n "$fa_moved" ]; then' 'if false; then'; then
      hh_close_case "$hb_tmp/hh_sab.sh"
      if hh_refused_with 'changed after the last AUDIT entry'; then
        fault "sabotage proof: dropping the post-audit diff test left its refusal standing"
      else
        pass "sabotage proof: the post-audit refusal rests on the diff test (1.22.0)"
      fi
    else
      fault "sabotage proof for the post-audit refusal could not be built"
    fi
    rm -f "$hh_state"
    hh_git rm -q src.txt >/dev/null 2>&1; hh_git commit -q -m revert-src >/dev/null 2>&1

    # 6. no AUDIT entry on this run's record.
    hh_journal "## iter 2/5 | sess-1-000000 | 2026-01-01 | T1 | done:::Checkpoint: $hh_h1"
    hh_h2="$(hh_git rev-parse HEAD)"
    hh_backlog '' "Hunted: $hh_h2 - 2026-01-01 - 0 Highs closed"
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m bk2 >/dev/null 2>&1
    hh_close_case "$hb_hook"
    if hh_refused_with 'holds no AUDIT entry headed with this run'; then
      pass "stop hook refuses a hunt close with no AUDIT entry on this run's record (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close that no audit of this run supports"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'if [ -z "$fa_line" ]; then' 'if false; then'; then
      hh_close_case "$hb_tmp/hh_sab.sh"
      if hh_refused_with 'holds no AUDIT entry'; then
        fault "sabotage proof: dropping the no-audit test left its refusal standing"
      else
        pass "sabotage proof: the no-audit refusal rests on its own test (1.22.0)"
      fi
    else
      fault "sabotage proof for the no-audit refusal could not be built"
    fi
    rm -f "$hh_state"

    # 7. the Hunted section names no commit; and an AUDIT entry whose
    #    Checkpoint does not resolve.
    hh_h3="$(hh_git rev-parse HEAD)"
    hh_journal "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $hh_h3"
    hh_backlog '' ''
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m bk3 >/dev/null 2>&1
    hh_close_case "$hb_hook"
    if hh_refused_with 'the ## Hunted section of BACKLOG.md does not name a commit'; then
      pass "stop hook refuses a hunt close whose Hunted section names no commit (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close with no Hunted line"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'elif [ -z "$conv_hash" ] || ! git -C "$root" rev-parse --verify --quiet "$conv_hash^{commit}" >/dev/null 2>&1; then' 'elif false; then'; then
      hh_close_case "$hb_tmp/hh_sab.sh"
      if hh_refused_with 'does not name a commit'; then
        fault "sabotage proof: dropping the certified-hash resolution left its refusal standing"
      else
        pass "sabotage proof: the no-commit refusal rests on the hash resolution (1.22.0)"
      fi
    else
      fault "sabotage proof for the no-commit refusal could not be built"
    fi
    rm -f "$hh_state"
    hh_h4="$(hh_git rev-parse HEAD)"
    hh_journal "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: none (commit failed)"
    hh_backlog '' "Hunted: $hh_h4 - 2026-01-01 - 0 Highs closed"
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m bk4 >/dev/null 2>&1
    hh_write_state 3 5 highs
    hh_out="$(hh_run "$hb_hook" "$hh_decl")"
    if hh_refused_with 'carries no resolvable Checkpoint'; then
      pass "stop hook refuses a hunt close whose last AUDIT entry has no resolvable Checkpoint (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close on an audit with no checkpoint"
    fi
    rm -f "$hh_state"

    # 8. lint: the refusals above print as refusals (exit 1); the closing
    #    iteration's own unfilled Checkpoint and missing Hunted line print as
    #    pending (exit 0), because the prompt runs lint before both are
    #    written; a Medium line still refuses ahead of the pending shapes; and
    #    the accepted shape is clean.
    hh_lint() { CLAUDE_PROJECT_DIR="$hh_proj" bash "$hb_hook" --lint "$hh_proj" 2>/dev/null; }
    hh_write_state 3 5 highs
    hh_lo="$(hh_lint)"; hh_lrc=$?
    if [ "$hh_lrc" = 1 ] && printf '%s' "$hh_lo" | grep -qF 'no resolvable Checkpoint'; then
      pass "lint refuses a hunt close on an earlier audit's unresolvable Checkpoint (1.22.0)"
    else
      printf '%s\n' "$hh_lo"; fault "lint did not refuse the unresolvable checkpoint (rc $hh_lrc)"
    fi
    hh_journal "## iter 3/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: pending"
    hh_backlog '' ''
    hh_lo="$(hh_lint)"; hh_lrc=$?
    if [ "$hh_lrc" = 0 ] && printf '%s' "$hh_lo" | grep -qF 'clean apart from the close itself' && printf '%s' "$hh_lo" | grep -qF 'does not name a commit yet'; then
      pass "lint reports the closing iteration's own checkpoint and Hunted line as pending, exit 0 (1.22.0)"
    else
      printf '%s\n' "$hh_lo"; fault "lint did not report the closing iteration's pending shapes as pending (rc $hh_lrc)"
    fi
    # HOOK-HIGHS-6: a relaunched hunt. The section already holds an earlier
    # hunt's line and this run fixed a product path since; the closing
    # iteration's lint reports that line as pending, never refuses on it.
    printf 'fixed\n' > "$hh_proj/relaunch.txt"; hh_git add -A >/dev/null 2>&1; hh_git commit -q -m relaunch-fix >/dev/null 2>&1
    hh_journal "## iter 3/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: pending"
    hh_backlog '' "Hunted: $hh_h4 - 2026-01-01 - 0 Highs closed"
    hh_lo="$(hh_lint)"; hh_lrc=$?
    if [ "$hh_lrc" = 0 ] && printf '%s' "$hh_lo" | grep -qF 'clean apart from the close itself' && printf '%s' "$hh_lo" | grep -qF "an earlier hunt's"; then
      pass "lint reports a relaunched hunt's closing iteration as pending over the previous hunt's Hunted line (HOOK-HIGHS-6)"
    else
      printf '%s\n' "$hh_lo"; fault "lint refused a relaunched hunt's closing iteration on the previous hunt's Hunted line (rc $hh_lrc)"
    fi
    # Control: once this iteration's checkpoint is written, the old Hunted
    # line is what the close would certify, and lint refuses it.
    hh_journal "## iter 3/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $(hh_git rev-parse HEAD)"
    hh_lo="$(hh_lint)"; hh_lrc=$?
    if [ "$hh_lrc" = 1 ] && printf '%s' "$hh_lo" | grep -qF 'changed after the Hunted hash'; then
      pass "lint still refuses the previous hunt's Hunted line once the closing checkpoint is written (HOOK-HIGHS-6 control)"
    else
      printf '%s\n' "$hh_lo"; fault "lint let a stale Hunted line through after the closing checkpoint was written (rc $hh_lrc)"
    fi
    hh_journal "## iter 3/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: pending"
    # The later RATCHET fixtures certify hh_h1's tree; take the relaunch fix back out.
    hh_git rm -q relaunch.txt >/dev/null 2>&1; hh_git commit -q -m relaunch-undo >/dev/null 2>&1
    hh_backlog '- [ ] M1 (Medium, docs, documentation): meh. Acceptance: x.' ''
    hh_lo="$(hh_lint)"; hh_lrc=$?
    if [ "$hh_lrc" = 1 ] && printf '%s' "$hh_lo" | grep -qF 'Highs only'; then
      pass "lint refuses a Medium line ahead of the pending shapes (1.22.0)"
    else
      printf '%s\n' "$hh_lo"; fault "lint let a Medium line through as pending (rc $hh_lrc)"
    fi
    hh_h5="$(hh_git rev-parse HEAD)"
    hh_journal "## iter 3/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $hh_h5"
    hh_backlog '' "Hunted: $hh_h5 - 2026-01-01 - 0 Highs closed"
    hh_git add -A >/dev/null 2>&1; hh_git commit -q -m bk5 >/dev/null 2>&1
    hh_lo="$(hh_lint)"; hh_lrc=$?
    if [ "$hh_lrc" = 0 ] && printf '%s' "$hh_lo" | grep -qF 'jeffy lint: clean -'; then
      pass "lint is clean on the accepted hunt shape (1.22.0)"
    else
      printf '%s\n' "$hh_lo"; fault "lint refused the accepted hunt shape (rc $hh_lrc)"
    fi
    # 9. a standard state file over the same tree reads ## Converged, never
    #    ## Hunted: the hunt reading is keyed on the mode key alone.
    hh_write_state 3 5 ''
    hh_out="$(hh_run "$hb_hook" 'done <promise>JEFFY CONVERGED</promise>')"
    if [ "$(printf '%s' "$hh_out" | jq -r '.decision' 2>/dev/null)" = "block" ] && hh_reason | grep -qF 'CONVERGENCE REJECTED' \
      && hh_reason | grep -qF 'the ## Converged section of BACKLOG.md does not name a commit' \
      && tail -n 1 "$hh_proj/.jeffy/metrics/sess-1-000000.jsonl" | grep -q '"mode":"standard"'; then
      pass "a standard state file over a hunted tree reads ## Converged, and its metrics record mode standard (1.22.0)"
    else
      printf '%s\n' "$hh_out"; fault "the standard path read the hunt's Hunted section"
    fi
    rm -f "$hh_state"

    # 10. the close rests on this run's own clean audit: the last AUDIT entry
    #     of the run takes status hunted and no later primary entry of the run
    #     follows it. An audit that filed a High and was followed by the work
    #     is stale; an AUDIT entry headed salvage is bookkeeping; a later
    #     AUDIT entry supersedes an earlier hunted one. A ROTATION entry after
    #     the closing audit is additional, and the close stands.
    hh_h6="$(hh_git rev-parse HEAD)"
    hh_stale_case() { # $1... journal entries; commits them under a Hunted line naming hh_h6, then declares
      hh_journal "$@"
      hh_backlog '' "Hunted: $hh_h6 - 2026-01-01 - 0 Highs closed"
      hh_git add -A >/dev/null 2>&1; hh_git commit -q -m stale >/dev/null 2>&1
      hh_close_case "$hb_hook"
    }
    hh_stale_case "## iter 1/5 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Checkpoint: $hh_h6" \
      "## iter 2/5 | sess-1-000000 | 2026-01-01 | H1 | done:::Checkpoint: $hh_h6"
    if hh_refused_with 'carries status audit, not hunted'; then
      pass "stop hook refuses a hunt close whose last AUDIT entry filed a High and was never repeated (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close on a stale audit: the last AUDIT entry does not carry status hunted"
    fi
    rm -f "$hh_state"
    hh_stale_case "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | salvage:::Checkpoint: $hh_h6"
    if hh_refused_with 'carries status salvage, not hunted'; then
      pass "stop hook refuses a hunt close on an AUDIT entry headed salvage (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close on an AUDIT entry whose status word is salvage"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'elif [ "$fa_st" != "hunted" ]; then' 'elif false; then'; then
      hh_close_case "$hb_tmp/hh_sab.sh"
      if hh_refused_with 'not hunted'; then
        fault "sabotage proof: dropping the status test left its refusal standing"
      else
        pass "sabotage proof: the stale-audit refusal rests on the status test (1.24.0)"
      fi
    else
      fault "sabotage proof for the stale-audit refusal could not be built"
    fi
    rm -f "$hh_state"
    hh_stale_case "## iter 1/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $hh_h6" \
      "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Checkpoint: $hh_h6"
    if hh_refused_with 'carries status audit, not hunted'; then
      pass "a later AUDIT entry of the run supersedes an earlier hunted one (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook closed a hunt on an earlier hunted entry although a later audit of the run did not close"
    fi
    rm -f "$hh_state"
    hh_stale_case "## iter 1/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $hh_h6" \
      "## iter 2/5 | sess-1-000000 | 2026-01-01 | H1 | done:::Checkpoint: $hh_h6"
    if hh_refused_with 'a later entry of this run follows it'; then
      pass "stop hook refuses a hunt close when the run worked on after its hunted audit (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook accepted a hunt close whose hunted audit is not the run's closing entry"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'elif [ "$fa_after" = 1 ]; then' 'elif false; then'; then
      hh_close_case "$hb_tmp/hh_sab.sh"
      if hh_refused_with 'a later entry of this run follows it'; then
        fault "sabotage proof: dropping the closing-entry test left its refusal standing"
      else
        pass "sabotage proof: the worked-after-the-audit refusal rests on its own test (1.24.0)"
      fi
    else
      fault "sabotage proof for the worked-after-the-audit refusal could not be built"
    fi
    rm -f "$hh_state"
    hh_stale_case "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $hh_h6" \
      "## iter 2/5 | sess-1-000000 | 2026-01-01 | ROTATION | rotation:::Rotated."
    if [ -z "$hh_out" ] && [ ! -f "$hh_state" ]; then
      pass "stop hook accepts a hunt close whose hunted audit is followed only by a ROTATION entry (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook refused a legal hunt close over the ROTATION entry its closing iteration appended"
    fi
    rm -f "$hh_state"
    # The status word is read in any letter case: the ledger's own certified
    # line is spelled "Hunted:", one word from the entry heading (R15).
    hh_bad=""
    for hh_st in Hunted HUNTED; do
      hh_stale_case "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | $hh_st:::Checkpoint: $hh_h6"
      [ -z "$hh_out" ] && [ ! -f "$hh_state" ] || hh_bad="$hh_bad [$hh_st]"
      rm -f "$hh_state"
    done
    if [ -z "$hh_bad" ]; then
      pass "stop hook accepts a hunt close whose AUDIT status is hunted in any letter case"
    else
      printf '%s\n' "$hh_out"; fault "stop hook refused a legal hunt close over the letter case of its status word:$hh_bad"
    fi

    # 11. a standard RATCHET is never certified by a hunt's accepted close.
    #     The metrics line for hh_h1 (fixture 2) reads mode highs, verdict
    #     accepted; a later standard run ratcheting over that hash is refused.
    #     A record with no mode field predates hunts and is a standard one, so
    #     it still certifies, as a mode standard record does.
    hh_ratchet_case() { # $1 hook path, $2 the Converged hash; a second run, standard, typed RATCHET
      hh_journal "## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: $hh_h6" \
        '## iter 1/3 | sess-1-000001 | 2026-01-01 | RATCHET | converged:::Task: re-declared an unchanged tree.'
      printf '# Plan\n\n## Verify command\nCommand: none\n\n## Surface inventory\n- [x] core: swept at abc1234 - all entry points probed\n' > "$hh_proj/PLAN.md"
      printf '# Backlog\n\n## Now\n\n## Next\n\n## Later\n\n## Converged\n\nConverged: %s - 2026-01-01\n' "$2" > "$hh_proj/BACKLOG.md"
      rm -f "$hh_proj/.jeffy/metrics/sess-1-000001.jsonl"
      hh_git add -A >/dev/null 2>&1
      # A real run's certifying record is written after its last checkpoint, so
      # base_head never carries it; hh_keep_record models a shipped one.
      [ "${hh_keep_record:-0}" = 1 ] || hh_git rm -r -q --cached --ignore-unmatch .jeffy/metrics >/dev/null 2>&1
      hh_git commit -q -m ratchet >/dev/null 2>&1
      {
        printf -- '---\nsession_id: sess-1\niteration: 1\nmax_iterations: 3\nprompt_path: %s\nfocus:\n' "$hb_tmp/prompt.txt"
        printf 'completion_promise: JEFFY CONVERGED\nstarted_at: 2026-01-01T00:00:01Z\nbase_head: %s\n---\nJeffy loop state.\n' "$(hh_git rev-parse HEAD)"
      } > "$hh_state"
      hh_out="$(hh_run "$1" 'done <promise>JEFFY CONVERGED</promise>')"
    }
    hh_ratchet_refused() { [ "$(printf '%s' "$hh_out" | jq -r '.decision' 2>/dev/null)" = "block" ] && hh_reason | grep -qF 'nothing records that the Stop hook accepted that declaration'; }
    hh_ratchet_case "$hb_hook" "$hh_h1"
    if hh_ratchet_refused; then
      pass "stop hook refuses a standard RATCHET over a hash only a hunt's accepted close records (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "a hunt's accepted close certified a standard RATCHET: the certification reader ignored the record's mode"
    fi
    # shellcheck disable=SC2016  # the fragment is hook source, matched literally
    if hh_sabotage 'select((.mode // "standard") != "highs") | ' ''; then
      hh_ratchet_case "$hb_tmp/hh_sab.sh" "$hh_h1"
      if hh_ratchet_refused; then
        fault "sabotage proof: dropping the mode test left the hunt-record refusal standing"
      else
        pass "sabotage proof: the hunt-record refusal rests on the record's mode (1.24.0)"
      fi
    else
      fault "sabotage proof for the hunt-record refusal could not be built"
    fi
    rm -f "$hh_state"
    rm -rf "$hh_proj/.jeffy/metrics"
    hh_ratchet_case "$hb_hook" "$hh_h1"
    if hh_ratchet_refused; then
      pass "with no metrics record at all, a standard RATCHET after an earlier run's hunted close is refused (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "a standard RATCHET was certified with no metrics record, over an earlier run that closed hunted"
    fi
    rm -f "$hh_state"
    mkdir -p "$hh_proj/.jeffy/metrics"
    printf '{"run_token":"old-1-000000","declaration":{"hash":"%s","verdict":"accepted","reason":null}}\n' "$hh_h5" > "$hh_proj/.jeffy/metrics/old-1-000000.jsonl"
    hh_ratchet_case "$hb_hook" "$hh_h5"
    if [ -z "$hh_out" ] && [ ! -f "$hh_state" ]; then
      pass "stop hook accepts a RATCHET certified by a legacy accepted record that carries no mode field (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook refused a RATCHET over a legacy accepted record with no mode field, which is a standard record"
    fi
    rm -f "$hh_state"
    printf '{"run_token":"old-1-000000","mode":"standard","declaration":{"hash":"%s","verdict":"accepted","reason":null}}\n' "$hh_h5" > "$hh_proj/.jeffy/metrics/old-1-000000.jsonl"
    hh_ratchet_case "$hb_hook" "$hh_h5"
    if [ -z "$hh_out" ] && [ ! -f "$hh_state" ]; then
      pass "stop hook accepts a RATCHET certified by an accepted mode standard record (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook refused a RATCHET over an accepted standard-mode record"
    fi
    rm -f "$hh_state"
    # The same record, committed before the run began: a repository shipped it.
    hh_keep_record=1
    hh_ratchet_case "$hb_hook" "$hh_h5"
    hh_keep_record=0
    if hh_ratchet_refused; then
      pass "stop hook refuses a RATCHET certified only by a record base_head already carries"
    else
      printf '%s\n' "$hh_out"; fault "a record the repository shipped certified a RATCHET"
    fi
    rm -f "$hh_state"

    # 12. no git HEAD: the diff against the audit's checkpoint cannot be
    #     derived, and the Hunted line is a git-only artifact, but the AUDIT
    #     entry needs no git and the close still rests on it.
    hh_saved_proj="$hh_proj"; hh_saved_state="$hh_state"
    hh_proj="$hb_tmp/huntnogit"; hh_state="$hh_proj/.claude/jeffy-loop.local.md"
    mkdir -p "$hh_proj/.claude"
    hh_plan true; hh_backlog '' ''
    hh_journal '## iter 2/5 | sess-1-000000 | 2026-01-01 | T1 | done:::Checkpoint: none (no git)'
    hh_close_case "$hb_hook"
    if hh_refused_with 'holds no AUDIT entry headed with this run'; then
      pass "stop hook refuses a hunt close with no AUDIT entry in a project with no git HEAD (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "a hunt closed with no AUDIT entry at all in a project with no git HEAD"
    fi
    rm -f "$hh_state"
    hh_journal '## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | audit:::Checkpoint: none (no git)'
    hh_close_case "$hb_hook"
    if hh_refused_with 'carries status audit, not hunted'; then
      pass "stop hook reads the closing audit's status in a project with no git HEAD (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "a hunt closed on an audit that did not close it in a project with no git HEAD"
    fi
    rm -f "$hh_state"
    hh_journal '## iter 2/5 | sess-1-000000 | 2026-01-01 | AUDIT | hunted:::Checkpoint: none (no git)'
    hh_close_case "$hb_hook"
    if [ -z "$hh_out" ] && [ ! -f "$hh_state" ] && grep -q 'no git HEAD' "$hb_tmp/hh_err.txt"; then
      pass "stop hook accepts a hunt close on a hunted audit in a project with no git HEAD, and says what it could not compare (1.24.0)"
    else
      printf '%s\n' "$hh_out"; fault "stop hook refused a legal hunt close in a project with no git HEAD"
    fi
    rm -f "$hh_state"
    hh_proj="$hh_saved_proj"; hh_state="$hh_saved_state"

    # A link a repository tracks at a temp name the engine used to fix is never
    # written through: the state rewrite and verify-last.json both use fresh names.
    hl_victim="$hb_tmp/link-victim"; printf 'victim\n' > "$hl_victim"
    hl_proj="$hb_tmp/link-proj"; mkdir -p "$hl_proj/.claude" "$hl_proj/.jeffy/metrics"
    ln -s "$hl_victim" "$hl_proj/.claude/jeffy-loop.local.md.tmp" 2>/dev/null || true
    ln -s "$hl_victim" "$hl_proj/.jeffy/metrics/verify-last.json" 2>/dev/null || true
    if [ ! -L "$hl_proj/.jeffy/metrics/verify-last.json" ]; then
      skip "hook writes never follow a tracked link (this filesystem made no symlink)"
    else
      hl_saved_proj="$hb_proj"; hl_saved_state="$hb_state"
      hb_proj="$hl_proj"; hb_state="$hl_proj/.claude/jeffy-loop.local.md"
      hb_write_state sess-1 1 5
      hl_out="$(hb_run sess-1 'still working' '' 2>/dev/null)"
      if [ "$(cat "$hl_victim")" = victim ] && [ ! -L "$hb_state" ] && grep -q '^iteration: 2$' "$hb_state" && [ -n "$hl_out" ]; then
        pass "stop hook re-feed does not write through a link at the old temp name"
      else
        printf '%s\n' "$hl_out"; fault "stop hook wrote through a link at its temp name"
      fi
      printf '## Verify command\nCommand: echo 7 passed\nOracle class: deterministic\nVerify summary pattern: passed\n' > "$hl_proj/PLAN.md"
      bash skills/jeffy/hooks/lib/quiet-verify.sh "$hl_proj/PLAN.md" "$hl_proj" >/dev/null 2>"$hb_tmp/hl_err.txt"
      if [ "$(cat "$hl_victim")" = victim ] && [ ! -L "$hl_proj/.jeffy/metrics/verify-last.json" ] \
        && [ "$(jq -r .count "$hl_proj/.jeffy/metrics/verify-last.json" 2>/dev/null)" = 7 ]; then
        pass "quiet-verify replaces a link at verify-last.json and still records the count"
      else
        cat "$hb_tmp/hl_err.txt"; fault "quiet-verify wrote through a link at verify-last.json"
      fi
      hb_proj="$hl_saved_proj"; hb_state="$hl_saved_state"
    fi

    rm -rf "$hb_tmp"
  fi
else
  skip "stop hook behavior checks (jq not on PATH)"
fi

# W. The declaration gate over an honest close. Each arm builds the close the
#    iteration prompt lays out, step by step, against the real hook, then changes
#    one thing, so every refusal sits beside the accepted close it must not touch.
# shellcheck disable=SC2119,SC2120  # the helpers' arguments are optional
if command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
  rv_tmp="$(mktemp -d)"
  rv_hook="$PWD/skills/jeffy/hooks/stop-hook.sh"
  rv_qv="$PWD/skills/jeffy/hooks/lib/quiet-verify.sh"
  rv_sid=dddddddd-0000-4000-8000-000000000001
  rv_run=dddddddd-093000
  rv_n=0
  printf 'ITERATION PROMPT STUB\n' > "$rv_tmp/prompt.txt"
  rv_git() { git -C "$rv_r" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
  rv_edit() { # $1 sed program, $2 file; no -i, BSD and GNU sed disagree on it
    sed "$1" "$2" > "$2.t" && mv "$2.t" "$2"
  }
  rv_new() {
    rv_n=$((rv_n + 1)); rv_r="$rv_tmp/r$rv_n"
    mkdir -p "$rv_r/src" "$rv_r/.claude"
    git -C "$rv_r" init -q
    printf 'def answer():\n    return 42\n' > "$rv_r/src/calc.py"
    printf 'grep -q "return 42" src/calc.py || grep -q "return 42" .jeffy/attic/calc.py\n' > "$rv_r/suite.sh"
    printf '.claude/jeffy-loop.local.md\n.claude/jeffy-loop.local.md.refused\n.jeffy/scratch/\n' > "$rv_r/.gitignore"
    rv_git add -A; rv_git commit -qm init
    rv_b0="$(rv_git rev-parse HEAD)"
  }
  rv_plan() { # $1 inventory rows, $2 Command, default the suite
    { printf '# Plan\n\n## Verify command\nCommand: %s\nOracle class: unit tests\nEnvironment fingerprint: linux bash, excludes nothing, enumerated by ls suite.sh\n\n## Surface inventory\n' "${2:-bash suite.sh}"
      printf '%s\n' "$1"; } > "$rv_r/PLAN.md"
  }
  rv_backlog() { # $1 Now body
    printf '# Backlog\n\n## Now\n%s\n\n## Next\n\n## Later\n\n## Proposed\n\n## Settled classes\n\n## Declined\n\n## Converged\n' "${1:-}" > "$rv_r/BACKLOG.md"
  }
  rv_state() { # $1 iteration, $2 max, $3... extra frontmatter lines
    { rv_i="$1"; rv_m="$2"; shift 2
      printf -- '---\nsession_id: %s\niteration: %s\nmax_iterations: %s\nprompt_path: %s\nfocus: \ncompletion_promise: JEFFY CONVERGED\n' "$rv_sid" "$rv_i" "$rv_m" "$rv_tmp/prompt.txt"
      for rv_x in "$@"; do printf '%s\n' "$rv_x"; done
      printf 'started_at: 2026-11-01T09:30:00Z\nbase_head: %s\n---\nstate\n' "$rv_b0"; } > "$rv_r/.claude/jeffy-loop.local.md"
  }
  rv_audit() { # $1 the paths glob, default src/*; $2 the row, %s for the audit hash
    mkdir -p "$rv_r/.jeffy/probes/core"
    printf '%s\n' "${1:-src/*}" > "$rv_r/.jeffy/probes/core/paths"
    printf 'none\n' > "$rv_r/.jeffy/probes/core/claims"
    rv_backlog
    printf '# Journal\n\n## iter 1/10 | %s | 2026-11-01 | AUDIT | audit\n\nTask: audit\nVerification: zero High zero Medium.\nCheckpoint: pending\n' "$rv_run" > "$rv_r/JOURNAL.md"
    rv_plan "- [ ] core: pending"
    rv_git add -A; rv_git commit -qm 'jeffy: iter 1/10 AUDIT audit'
    rv_a1="$(rv_git rev-parse HEAD)"
    # shellcheck disable=SC2059  # the row is the format
    rv_row="$(printf -- "${2:-- [x] core: swept at %s via .jeffy/probes/core - known answers}" "$rv_a1")"
    rv_plan "$rv_row"
    rv_edit "s/Checkpoint: pending/Checkpoint: $rv_a1/" "$rv_r/JOURNAL.md"
    rv_git add -A; rv_git commit -qm 'jeffy: iter 1/10 bookkeeping'
  }
  rv_gate() { # the declaring iteration; $1 the verdict line, $2 the Verification text
    mkdir -p "$rv_r/.jeffy/evaluator"
    printf 'run %s invocation 1\nbash suite.sh exit 0\n\n%s\n' "$rv_run" "${1:-Verdict: PASS}" > "$rv_r/.jeffy/evaluator/$rv_run-1.md"
    printf '\n## iter 2/10 | %s | 2026-11-01 | EVALUATOR | converged\n\nTask: gate\nVerification: %s\nCheckpoint: pending\n' "$rv_run" "${2:-Evaluator: PASS - clean.}" >> "$rv_r/JOURNAL.md"
    rv_git add -A; rv_git commit -qm 'jeffy: iter 2/10 EVALUATOR converged'
    rv_h="$(rv_git rev-parse HEAD)"
    rv_edit "s/Checkpoint: pending/Checkpoint: $rv_h/" "$rv_r/JOURNAL.md"
    printf 'Converged: %s - 2026-11-01\n' "$rv_h" >> "$rv_r/BACKLOG.md"
    rv_git add -A; rv_git commit -qm 'jeffy: iter 2/10 bookkeeping'
    rv_state 2 10
  }
  rv_close() { rv_new; rv_audit "${1:-}" "${2:-}"; rv_gate; }
  rv_fire() { # $1 last assistant message, default the promise
    jq -n --arg s "$rv_sid" --arg m "${1-Run report. <promise>JEFFY CONVERGED</promise>}" '{session_id:$s,last_assistant_message:$m,hook_event_name:"Stop"}' > "$rv_tmp/in"
    ( cd "$rv_r" && CLAUDE_PROJECT_DIR="$rv_r" bash "$rv_hook" < "$rv_tmp/in" ) > "$rv_tmp/out" 2> "$rv_tmp/err"
  }
  rv_verdict() { tail -n 1 "$rv_r/.jeffy/metrics/$rv_run.jsonl" 2>/dev/null | jq -r '.declaration.verdict // "null"'; }
  rv_said() { jq -r '.reason // ""' "$rv_tmp/out" 2>/dev/null | grep -qF -- "$1"; }
  rv_accepted() { # $1 what the arm proves
    if [ "$(rv_verdict)" = accepted ] && [ ! -f "$rv_r/.claude/jeffy-loop.local.md" ]; then
      pass "$1"
    else
      cat "$rv_tmp/out" "$rv_tmp/err"; fault "$1: the declaration was not accepted"
    fi
  }
  rv_refused() { # $1 text the refusal must carry, $2 what the arm proves
    if rv_said "$1"; then
      pass "$2"
    else
      cat "$rv_tmp/out" "$rv_tmp/err"; fault "$2: no refusal carrying [$1]"
    fi
  }
  rv_ledger() { # $1 line for Now; the commit lands after the Converged line, loop memory only
    rv_tmpf="$rv_tmp/ledger"
    awk -v l="$1" '$0 == "## Now" { print; print l; next } { print }' "$rv_r/BACKLOG.md" > "$rv_tmpf" && mv "$rv_tmpf" "$rv_r/BACKLOG.md"
    rv_git add -A; rv_git commit -qm ledger
    rv_state 2 10
  }

  rv_close; rv_fire
  rv_accepted "gate fixture: the honest close is accepted"

  # A blocked High or Medium blocks; a blocked Low is carried.
  rv_close; rv_ledger '- [b] H1 (High, runtime, correctness): blocked on a decision'; rv_fire
  rv_refused 'H1 (High' "stop hook refuses a declaration over a blocked High"
  rv_close; rv_ledger '- [b] M1 (Medium, runtime, correctness): blocked on a decision'; rv_fire
  rv_refused 'M1 (Medium' "stop hook refuses a declaration over a blocked Medium"
  rv_close; rv_ledger '- [b] L1 (Low, docs, correctness): blocked on a decision'; rv_fire
  rv_accepted "stop hook accepts a declaration over a blocked Low"
  rv_close; rv_ledger '- [b] H1 (High, runtime, correctness): blocked on a decision'; rv_state 10 10; rv_fire 'budget spent'
  if ! grep -q '^extension_granted: 1' "$rv_r/.claude/jeffy-loop.local.md" 2>/dev/null; then
    pass "a blocked High does not buy the closing extension"
  else
    fault "a blocked High bought the closing extension"
  fi

  # The fire log on the declaration path: a refusal leaves one line naming its
  # rule and says the name, an accepted close leaves none, and a log that
  # cannot be written changes no verdict.
  rv_close; rv_ledger '- [b] H1 (High, runtime, correctness): blocked on a decision'; rv_fire
  if [ "$(fl_n "$rv_r")" = 1 ] && [ "$(fl_has "$rv_r" "declaration${fl_tab}backlog-open-high-medium")" = 1 ] \
    && rv_said '(rule backlog-open-high-medium)'; then
    pass "a refused declaration appends one fire line naming its rule, and the reason names the rule"
  else
    cat "$rv_tmp/out" "$rv_tmp/err"; cat "$rv_r"/.jeffy/metrics/*.fires.tsv 2>/dev/null
    fault "a refused declaration left no fire line naming its rule, or its reason names no rule"
  fi
  rv_close; rv_fire
  if [ "$(rv_verdict)" = accepted ] && [ "$(fl_n "$rv_r")" = 0 ]; then
    pass "an accepted declaration appends no fire line (control)"
  else
    cat "$rv_tmp/out" "$rv_tmp/err"; cat "$rv_r"/.jeffy/metrics/*.fires.tsv 2>/dev/null
    fault "an accepted declaration appended a fire line, or the honest close was not accepted"
  fi
  rv_close; rv_ledger '- [b] H1 (High, runtime, correctness): blocked on a decision'
  printf 'not a directory\n' > "$rv_r/.jeffy/metrics"; rv_fire
  if rv_said 'H1 (High' && [ "$(jq -r '.decision' "$rv_tmp/out" 2>/dev/null)" = block ] \
    && grep -qF 'could not append' "$rv_tmp/err"; then
    pass "a fire log that cannot be written is said on stderr and the refusal stands"
  else
    cat "$rv_tmp/out" "$rv_tmp/err"
    fault "a fire log that cannot be written was not said on stderr, or it changed the refusal"
  fi

  # The tree the Verify command grades is the tree the certified commit holds.
  rv_close; printf '# edited\n' >> "$rv_r/src/calc.py"; rv_fire
  rv_refused 'uncommitted change at src/calc.py' "stop hook refuses a declaration over an uncommitted product edit"
  rv_close; printf 'note\n' >> "$rv_r/JOURNAL.md"; printf '{}\n' > "$rv_r/.claude/settings.local.json"; rv_fire
  rv_accepted "an uncommitted loop memory file does not refuse a declaration"

  # git that cannot read HEAD is not a clean tree.
  rv_close; printf 'not a config\n' > "$rv_r/.git/config"; rv_fire
  rv_refused 'git cannot read HEAD' "stop hook refuses a declaration when git cannot read HEAD"

  # Severity floor shapes.
  rv_close; rv_ledger '1. [ ] H1 (High, runtime, correctness): open'; rv_fire
  rv_refused 'H1 (High' "stop hook reads a numbered task line as open"
  rv_close; rv_ledger '- [] H1 (High, runtime, correctness): open'; rv_fire
  rv_refused 'H1 (High' "stop hook reads an empty bracket as an open task"
  rv_close; rv_edit 's/^## Later$/## later/' "$rv_r/BACKLOG.md"; rv_git add -A; rv_git commit -qm heading; rv_state 2 10; rv_fire
  rv_refused 'is not read as a ledger section' "stop hook refuses a ledger heading it would not read"

  # Pipelines in the Command.
  rv_command() { # $1 Command; re-records PLAN.md after the close
    rv_plan "$rv_row" "$1"; rv_git add -A; rv_git commit -qm command; rv_state 2 10
  }
  # shellcheck disable=SC2016  # read by the hook, not this shell
  rv_close; rv_command 'git --version | head -n 1; bash suite.sh | tee out.log'; rv_fire
  rv_refused 'early-closing stage' "stop hook refuses an early closer ahead of a later pipeline"
  rv_close; rv_command 'set -o pipefail; git --version | head -n 1; bash suite.sh | tee out.log'; rv_fire
  if ! rv_said 'early-closing stage'; then
    pass "set -o pipefail at the head of the Command answers that refusal"
  else
    fault "the refusal that names set -o pipefail refused a Command opening with it"
  fi
  # J2: the second bar of || is not a pipe. The hook carried its own copy of
  # the wrapper's early-closer pattern one anchor short - a bare [|] where
  # jeffy_verify_pipefail carries (^|[^|])[|] - so it read the second bar of
  # || as a pipe and refused this Command on the premise that pipefail was
  # off for the whole Command, while the engine's own predicate answered -o
  # and really ran it under pipefail. The premise was false, and the arm is
  # written as an accepted close rather than as a silence so the Command the
  # engine actually runs has to carry the whole declaration.
  rv_close; rv_command 'bash suite.sh || grep -q ok log; git --version | sort > /dev/null'; rv_fire
  rv_accepted "an || branch into a grep -q is not an early closer ahead of a later pipeline"
  rv_close; rv_command 'git --version | head -n 1; bash suite.sh'; rv_fire
  rv_accepted "a truncator followed by another command is not the last stage"
  rv_close; rv_command 'no-such-binary-for-jeffy --run'; rv_fire
  rv_refused "could not start in the hook's environment" "stop hook names exit 127 as a command that could not start"

  # Staleness spellings: each row was swept before a product edit.
  rv_stale_case() { # $1 paths glob, $2 row form
    rv_new; rv_audit "$1" "${2:-}"
    printf '# edited\n' >> "$rv_r/src/calc.py"; rv_git add -A; rv_git commit -qm 'jeffy: iter 2/10 edit'
    rv_gate; rv_fire
  }
  rv_stale_bad=""
  for rv_glob in './src/calc.py' 'src/' 'src' 'src/**/*.py'; do
    rv_stale_case "$rv_glob"
    rv_said 'stale' || rv_stale_bad="$rv_stale_bad [$rv_glob]"
  done
  rv_stale_case 'src/*' '- [x] core: Swept at commit %s via .jeffy/probes/core - known answers'
  rv_said 'stale' || rv_stale_bad="$rv_stale_bad [Swept at commit]"
  if [ -z "$rv_stale_bad" ]; then
    pass "the staleness gate reads every spelling of a paths line and a swept row"
  else
    fault "the staleness gate did not read:$rv_stale_bad"
  fi

  # A rename into loop memory is a change to the path it left.
  rv_close; mkdir -p "$rv_r/.jeffy/attic"; rv_git mv src/calc.py .jeffy/attic/calc.py; rv_git commit -qm moved; rv_state 2 10; rv_fire
  rv_refused 'product path src/calc.py changed after' "stop hook sees a rename into loop memory as a product change"
  rv_close; mkdir -p "$rv_r/.jeffy/attic"; rv_git mv src/calc.py .jeffy/attic/calc.py; rv_fire
  rv_refused 'uncommitted change at src/calc.py' "stop hook sees a staged, uncommitted rename into loop memory as an uncommitted product change"

  # Inventory rows.
  rv_close; rv_plan "$rv_row
- [ ] <file>: unswept"; rv_git add -A; rv_git commit -qm row; rv_state 2 10; rv_fire
  rv_refused 'unswept' "a <file> surface is a row, only the template's <surface> is a placeholder"
  rv_close; rv_plan "$rv_row
$(printf -- '- [ ] caf\351: unswept')"; rv_git add -A; rv_git commit -qm row; rv_state 2 10; rv_fire
  rv_refused 'unswept' "one non-UTF-8 byte does not hide an unswept row"

  # K1: a row whose recorded hash this history does not carry certifies nothing,
  # and the derivation used to skip it - so the failure and the pass were the
  # same observation and a declaration was accepted over a map nobody checked.
  # The 40 zeroes are a well-formed hash that is not a commit here, which is the
  # state a squash-merge, a rebase, an amend or a gc leaves a real row in.
  rv_close '' '- [x] core: swept at 0000000000000000000000000000000000000000 via .jeffy/probes/core - known answers'
  rv_git add -A; rv_git commit -qm gonehash; rv_state 2 10; rv_fire
  rv_refused 'records a commit this history does not carry' "a swept row anchored to a commit this history lost is refused rather than read as fresh (K1)"
  # The sabotage proof: with the tally removed the row is swallowed again and the
  # same sandbox converges, so the arm above is testing the guard and not the
  # fixture. The fragment is the increment alone, matched literally.
  rv_sab_src="$rv_hook"
  # shellcheck disable=SC2016  # the fragment is hook source, matched literally
  rv_sab_n="$(grep -cF -- 'jsr_gone=$((jsr_gone + 1))' "$rv_hook")"
  if [ "$rv_sab_n" = "1" ]; then
    mkdir -p "$rv_tmp/sab/lib" && cp skills/jeffy/hooks/lib/*.sh "$rv_tmp/sab/lib/"
    # shellcheck disable=SC2016  # both fragments are hook source, matched literally
    awk -v a='jsr_gone=$((jsr_gone + 1))' -v b='jsr_gone=$((jsr_gone + 0))' \
      '{ i = index($0, a); if (i) $0 = substr($0, 1, i - 1) b substr($0, i + length(a)) } { print }' \
      "$rv_hook" > "$rv_tmp/sab/stop-hook.sh"
    rv_hook="$rv_tmp/sab/stop-hook.sh"
    rv_close '' '- [x] core: swept at 0000000000000000000000000000000000000000 via .jeffy/probes/core - known answers'
    rv_git add -A; rv_git commit -qm gonehash2; rv_state 2 10; rv_fire
    if rv_said 'records a commit this history does not carry'; then
      fault "sabotage proof: the refusal survived removing the jsr_gone tally, so the arm is not testing it"
    else
      pass "sabotage proof: the lost-commit refusal rests on the jsr_gone tally (K1)"
    fi
    rv_hook="$rv_sab_src"
  else
    fault "sabotage proof for the lost-commit refusal could not be built: the increment occurs $rv_sab_n times, not once"
  fi

  # The verdict is the artifact.
  rv_new; rv_audit; rv_gate 'Verdict: PASS' 'Evaluator: PASS - invocation 1 of an earlier run returned Evaluator: REJECT, since closed.'; rv_fire
  rv_accepted "a closing entry quoting an earlier REJECT is not a REJECT when the artifact passes"
  rv_new; rv_audit; rv_gate 'Verdict: REJECT'; rv_fire
  rv_refused 'REJECT' "a REJECT artifact is refused whatever the journal says"

  # A CRLF claims file reads as the file it is.
  rv_new; rv_audit
  printf 'a battery\n' > "$rv_r/.jeffy/probes/core/README.md"; printf 'none\r\n' > "$rv_r/.jeffy/probes/core/claims"
  rv_git add -A; rv_git commit -qm 'jeffy: battery'; rv_gate; rv_fire
  if ! rv_said 'neither'; then
    pass "a CRLF claims file reading none is accepted as none"
  else
    fault "a CRLF claims file was refused as a malformed line"
  fi

  # A refused declaration on a run-ending path is said once, as a block.
  rv_ended() { # $1 what the arm proves
    if rv_said 'CONVERGENCE REFUSED' && [ ! -f "$rv_r/.claude/jeffy-loop.local.md" ]; then
      rv_fire
      if [ ! -s "$rv_tmp/out" ]; then
        pass "$1"
      else
        fault "$1: the next stop was not a no-op"
      fi
    else
      cat "$rv_tmp/out" "$rv_tmp/err"; fault "$1: the refusal was not delivered"
    fi
  }
  rv_noart() {
    rv_close; rm -f "$rv_r/.jeffy/evaluator/$rv_run-1.md"; rv_git add -A; rv_git commit -qm noart
    rv_edit '/^Checkpoint:/d' "$rv_r/JOURNAL.md"
    rv_edit 's/| EVALUATOR | converged/| T9 | done/' "$rv_r/JOURNAL.md"; rv_git add -A; rv_git commit -qm journal
  }
  rv_noart; rv_state 2 10 'max_wall_clock_seconds: 1' 'run_started_at: 1000000000'; rv_fire
  rv_ended "a refused declaration at the wall clock ceiling is delivered once"
  rv_noart; rv_state 2 10 'max_iteration_seconds: 1' 'iteration_started_at: 1000000000' 'overrun: 1'; rv_fire
  rv_ended "a refused declaration at the second overrun is delivered once"
  # J19: the missing-prompt end went through rm and exit in place, so the
  # refusal reached neither stream on the turn that ended the run.
  rv_noart; rv_state 2 10; mv "$rv_tmp/prompt.txt" "$rv_tmp/prompt.away"; rv_fire
  mv "$rv_tmp/prompt.away" "$rv_tmp/prompt.txt"
  rv_ended "a refused declaration at a missing iteration prompt is delivered once"

  # The shell watchdog ends the whole group: a piped Command outlives a kill of
  # its first process, and a stock macOS has no timeout(1) to do it.
  if command -v cygpath >/dev/null 2>&1; then
    skip "shell watchdog group kill (no process groups under Git Bash)"
  else
    rv_bin="$rv_tmp/bin"; mkdir -p "$rv_bin"
    for rv_t in bash sh sleep kill mkdir mktemp date rm wc tr head tail cat grep sed awk mv cut dirname basename jq git; do
      rv_tp="$(command -v "$rv_t")" && ln -s "$rv_tp" "$rv_bin/$rv_t"
    done
    rv_wd="$rv_tmp/wd"; mkdir -p "$rv_wd"
    printf '## Verify command\nCommand: bash -c "sleep 4; echo late > late.txt" | tee o.log\nOracle class: deterministic\n' > "$rv_wd/PLAN.md"
    rv_wd_s="$(date +%s)"
    PATH="$rv_bin" JEFFY_VERIFY_TIMEOUT_SECONDS=1 bash "$rv_qv" "$rv_wd/PLAN.md" "$rv_wd" >/dev/null 2>"$rv_tmp/wd.err"
    rv_wd_rc=$?
    rv_wd_e=$(( $(date +%s) - rv_wd_s ))
    sleep 5
    if [ "$rv_wd_rc" = 124 ] && [ "$rv_wd_e" -le 3 ] && [ ! -e "$rv_wd/late.txt" ]; then
      pass "the shell watchdog ends a piped Command at the bound and nothing writes after it"
    else
      cat "$rv_tmp/wd.err"; fault "the shell watchdog left a piped Command running (rc=$rv_wd_rc, late write: $([ -e "$rv_wd/late.txt" ] && echo yes || echo no))"
    fi
  fi

  # A product file under .claude/ is product: only the harness files are loop memory.
  rv_close; mkdir -p "$rv_r/.claude/commands"; printf 'ship\n' > "$rv_r/.claude/commands/ship.md"
  rv_git add -A; rv_git commit -qm product; rv_state 2 10; rv_fire
  rv_refused 'product path .claude/commands/ship.md changed after' "a product file under .claude/ moves the certified tree"

  # A Converged line naming a hash too short to be one certifies nothing.
  rv_close; rv_short="$(printf '%.6s' "$rv_h")"
  rv_edit "s/^Converged: $rv_h/Converged: $rv_short/" "$rv_r/BACKLOG.md"
  rv_git add -A; rv_git commit -qm short; rv_state 2 10; rv_fire
  if [ "$(rv_verdict)" != accepted ]; then
    pass "a Converged line naming a six-character hash is not accepted"
  else
    fault "a Converged line naming a six-character hash was accepted"
  fi

  # Fix, fix, revert, revert: the tree is back at its hash three work iterations ago.
  rv_close
  rv_state 1 9; rv_fire 'working'
  rv_fp="$(sed -n 's/^fingerprints: 1|[^|]*|\([^|]*\)|.*/\1/p' "$rv_r/.claude/jeffy-loop.local.md")"
  rv_state 4 9 "fingerprints: 1|T1|$rv_fp|1;2|T2|other-2|1;3|T3|other-3|1"
  rv_fire 'working'
  rv_said_osc=0; rv_said 'OSCILLATION' && rv_said_osc=1
  if [ -n "$rv_fp" ] && [ "$rv_said_osc" = 1 ]; then
    pass "stop hook notes a tree back at its hash three work iterations ago"
  else
    cat "$rv_tmp/out"; fault "stop hook did not note a three-back oscillation (fingerprint [$rv_fp])"
  fi

  # The bound stays inside the hook's own 1800s registration.
  rv_bd="$rv_tmp/bound"; mkdir -p "$rv_bd"
  printf '## Verify command\nCommand: true\nVerify duration: 1000s\n' > "$rv_bd/PLAN.md"
  # shellcheck disable=SC1090  # the wrapper is sourced as the hook sources it
  rv_bound="$( ( . "$rv_qv"; jeffy_verify_bound "$rv_bd/PLAN.md" "" ) 2>/dev/null)"
  if [ "$rv_bound" = 1740 ]; then
    pass "a long Verify duration clamps to 1740s, inside the hook's 1800s registration"
  else
    fault "a long Verify duration produced a bound of [$rv_bound], past the hook's registration"
  fi

  # The wrapper refuses what it cannot run, and check-claims what it cannot find.
  printf '## Verify command\nOracle class: deterministic\n' > "$rv_bd/PLAN.md"
  bash "$rv_qv" "$rv_bd/PLAN.md" "$rv_bd" >/dev/null 2>"$rv_tmp/qv.err"; rv_qv_rc=$?
  if [ "$rv_qv_rc" = 2 ] && grep -qF 'no Command: line' "$rv_tmp/qv.err"; then
    pass "the verify wrapper exits 2 on a PLAN.md with no Command line"
  else
    fault "the verify wrapper exited $rv_qv_rc on a PLAN.md with no Command line"
  fi
  bash skills/jeffy/hooks/lib/check-claims.sh "$rv_bd" no-such-battery >/dev/null 2>"$rv_tmp/cc.err"; rv_cc_rc=$?
  if [ "$rv_cc_rc" != 0 ] && grep -qF 'no such battery' "$rv_tmp/cc.err"; then
    pass "check-claims refuses a mistyped battery name rather than reading it as clean"
  else
    cat "$rv_tmp/cc.err"; fault "check-claims exited $rv_cc_rc on a mistyped battery name"
  fi

  # measure-surface: a name cannot zero the count and a link cannot hang it.
  # Git for Windows records an MSYS link as a plain file, so a hang here reads
  # as a fault under timeout where the host has one, never as a stuck run.
  rv_ms="$rv_tmp/ms"; mkdir -p "$rv_ms"; git -C "$rv_ms" init -q
  seq 1 20 > "$rv_ms/a.py"; printf 'x\n' > "$rv_ms/--oops.py"
  ln -s /dev/zero "$rv_ms/z.py" 2>/dev/null || true
  git -C "$rv_ms" add -A
  if command -v timeout >/dev/null 2>&1; then
    rv_ms_out="$(timeout 30 bash skills/jeffy/hooks/lib/measure-surface.sh "$rv_ms" 2>/dev/null | head -n 1)"
  else
    rv_ms_out="$(bash skills/jeffy/hooks/lib/measure-surface.sh "$rv_ms" 2>/dev/null | head -n 1)"
  fi
  if [ "$rv_ms_out" = "lines=21 files=2" ]; then
    pass "measure-surface counts past a flag-shaped file name and leaves a link out"
  else
    fault "measure-surface read [$rv_ms_out], expected lines=21 files=2"
  fi
  # Host-limited: the memory ceiling needs systemd-run and the cgroup signal a
  # container, so these two are held by text where no host here can run them.
  # shellcheck disable=SC2016  # the marker is source text
  check_markers skills/jeffy/hooks/lib/run-probe.sh 'MemoryMax=${mem_mb}M'
  check_markers skills/jeffy/hooks/lib/detect-sandbox.sh '(docker|containerd|kubepods|lxc|podman)'
else
  skip "declaration gate over an honest close (needs jq and git)"
fi

# T. The severity ceiling by class, derived from the Stop hook that enforces it
#    and compared against the iteration prompt that instructs the run. 1.19.0
#    put the ceiling in the hook and in plan-default.md, and the launcher
#    copies that template into a project only when PLAN.md is missing, so every
#    project that adopted Jeffy earlier kept a Method whose Medium arm permits
#    exactly the line the hook refuses, and nothing shipped told such a run the
#    rule had moved. The prompt is the one file every run reads at every turn
#    end whatever its own PLAN.md says, so the prompt is where the rule belongs
#    and this check is what keeps the two from drifting apart again. (AE1)
#    The hook is the authority and the prompt is compared against it, which is
#    check L's direction rather than check R's: the case arms are what actually
#    refuses a declaration, so a prompt naming a class the hook does not, or
#    omitting one it does, is the drift. Each arm is classified by its own body
#    rather than by its position - the arm whose body requires a Consequence
#    line is the Consequence arm - so swapping the two in the hook is caught
#    rather than absorbed. Every arm is accounted for: the classified count is
#    asserted, because an arm written in a shape this pattern misses would
#    otherwise leave the derived set unnoticed, which is check L's rule. Each
#    side is compared as a set, because an alternation lists alternatives and
#    claims no order among them, and each prompt side is asserted to have
#    matched exactly once, because a second statement concatenates into the
#    compared value, which is what check P was repaired for.
t_hook="skills/jeffy/hooks/stop-hook.sh"
t_prompt="skills/jeffy/references/iteration-prompt.txt"
if [ ! -f "$t_hook" ] || [ ! -f "$t_prompt" ]; then
  skip "severity ceiling by class (hook or prompt not readable)"
else
  t_arms="$(sed -n '/^jeffy_severity_class_violation/,/^}/p' "$t_hook" | awk '
      /^[[:space:]]+[a-z][a-z|-]*\)$/ {
        arm = $0; sub(/^[[:space:]]+/, "", arm); sub(/\)$/, "", arm); has = 0; next
      }
      arm != "" && /Consequence:/ && /grep -q/ { has = 1 }
      arm != "" && /;;[[:space:]]*$/ {
        printf "%s %s\n", (has ? "consequence" : "refused"), arm; arm = ""; has = 0
      }')"
  t_n="$(printf '%s\n' "$t_arms" | grep -c .)"
  t_ref_hook="$(printf '%s\n' "$t_arms" | sed -n 's/^refused //p' | tr '|' '\n' | sort -u | tr '\n' ' ')"
  t_con_hook="$(printf '%s\n' "$t_arms" | sed -n 's/^consequence //p' | tr '|' '\n' | sort -u | tr '\n' ' ')"
  if [ "$t_n" -ne 2 ]; then
    fault "the severity ceiling in $t_hook classified $t_n case arms, not 2; an arm written in a shape this check cannot read would leave the derived set unnoticed"
  elif [ -z "$t_ref_hook" ] || [ -z "$t_con_hook" ]; then
    fault "the severity ceiling's arms did not split into a refused set and a Consequence set (refused [$t_ref_hook], consequence [$t_con_hook]); the case arms moved and this check went blind"
  else
    # 1.22.0: the hunt prompt keeps the Severity discipline sentence byte for
    # byte, so it is compared against the same hook derivation.
    for t_pf in "$t_prompt" skills/jeffy/references/iteration-prompt-highs.txt; do
      [ -f "$t_pf" ] || continue
      t_ref_doc="$(grep -oE 'whose class is [a-z|-]+ is a Low' "$t_pf" | sed 's/^whose class is //; s/ is a Low$//')"
      t_con_doc="$(grep -oE 'whose class is [a-z|-]+ states Consequence' "$t_pf" | sed 's/^whose class is //; s/ states Consequence$//')"
      t_ref_n="$(printf '%s\n' "$t_ref_doc" | grep -c .)"
      t_con_n="$(printf '%s\n' "$t_con_doc" | grep -c .)"
      t_ref_set="$(printf '%s\n' "$t_ref_doc" | tr '|' '\n' | sort -u | tr '\n' ' ')"
      t_con_set="$(printf '%s\n' "$t_con_doc" | tr '|' '\n' | sort -u | tr '\n' ' ')"
      if [ "$t_ref_n" -ne 1 ] || [ "$t_con_n" -ne 1 ]; then
        fault "$t_pf states the ceiling's refused classes $t_ref_n times and its Consequence classes $t_con_n times; each is stated exactly once, or a second statement concatenates into the compared value"
      elif [ "$t_ref_set" != "$t_ref_hook" ] || [ "$t_con_set" != "$t_con_hook" ]; then
        fault "the severity ceiling disagrees between the engine and the instruction the run obeys: the hook refuses [$t_ref_hook] and requires Consequence of [$t_con_hook], while $t_pf states [$t_ref_set] and [$t_con_set]"
      else
        pass "the severity ceiling by class is derived from the Stop hook and stated the same way in $t_pf (refused $t_ref_hook, Consequence $t_con_hook)"
      fi
    done
  fi
fi

# S. A value handed to awk through -v is escape-processed by awk itself, so a
#    regular expression must never travel that way: a backslash-escaped dot
#    arrives as a plain dot and the pattern silently widens, while the same
#    string read by grep -E keeps its escapes. That is one definition with two
#    meanings, which is exactly what the comment above JEFFY_LOOP_MEMORY_RE
#    forbids, and gawk announced the difference on stderr at every single turn
#    end for as long as the variable had existed. Two assertions that really
#    are independent, which is what AB1 fixed: the behavioural half used to sit
#    inside the arm the static half gated, so a static fault suppressed it
#    outright, and the two shared one pass call, so a green run published one
#    line for two properties. Each reports its own verdict now, and a tree that
#    trips the detector is exactly the tree whose stderr is worth reading.
#    Statically, over every tracked shell script: a name assigned with -v and
#    then used in a regex position - the pattern operand of ~ or !~, which is
#    the right-hand side of the operator, or the pattern argument of sub, gsub,
#    match or split - is reported. The left operand is deliberately not read and
#    that is not a gap: there a name is the subject string rather than a
#    pattern, so awk's escape processing of a -v value cannot widen a regex
#    through it. What this arm does leave behind is one shape, and it was
#    derived by driving the detector over a fixture carrying every regex
#    position at once rather than reasoned about: a pattern operand wrapped in
#    parentheses is missed, because the pattern admits only whitespace between
#    the operator and the name. Caught in that same drive: bare, negated,
#    unspaced and concatenated pattern operands, and sub, gsub, match and split
#    with and without leading whitespace. (AE10) The -v names are read from the
#    file rather than listed here, so a site added later is covered without
#    editing this check, and the extraction is asserted non-empty because a
#    detector that found no names at all would pass over everything in silence.
#    The name reaches an ERE here, which this project treats as a defect where
#    the value comes from a document; this one is bounded by the pattern that
#    captured it, [A-Za-z_][A-Za-z0-9_]*, so it carries no metacharacter by
#    construction. Behaviourally: an ordinary re-feed of the shipped hook must
#    leave stderr empty. That is the half a static check cannot see and the
#    only half a user ever does, and no scenario in this suite read that stream
#    before - the lifecycle block forwards it and never asserts on it. (AA1)
# The file list is read NUL-delimited into an array and the name list line by
# line, because a detector that walks a split container silently skips the
# member it mis-splits - and a file this check never scans is exactly the
# unguarded site it exists to report, arriving as silence. (AC1)
s_files=()
if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
  while IFS= read -r -d '' s_f; do
    case "$s_f" in evals/*) continue ;; esac
    s_files+=("$s_f")
  done < <(git ls-files -z '*.sh')
fi
if [ "${#s_files[@]}" -eq 0 ]; then
  skip "awk -v regex-position check (not a git checkout, so the file list cannot be derived)"
else
  s_hits=""; s_names_n=0
  for s_f in "${s_files[@]}"; do
    s_names="$(grep -oE -- '-v [A-Za-z_][A-Za-z0-9_]*=' "$s_f" | sed 's/^-v //; s/=$//' | sort -u)"
    [ -n "$s_names" ] || continue
    while IFS= read -r s_v; do
      [ -n "$s_v" ] || continue
      s_names_n=$((s_names_n + 1))
      if grep -nE "[!]?~[[:space:]]*$s_v([^A-Za-z0-9_]|\$)|(sub|gsub)\([[:space:]]*${s_v}[,)]|match\([^,]*,[[:space:]]*${s_v}[,)]|split\([^,]*,[^,]*,[[:space:]]*${s_v}[,)]" "$s_f" >/dev/null; then
        s_hits="$s_hits $s_f:$s_v"
      fi
    done <<EOF_S
$s_names
EOF_S
  done
  if [ "$s_names_n" -eq 0 ]; then
    fault "the awk -v name extraction found no names at all across ${#s_files[@]} shell scripts; the detector is reading nothing and would pass over any regex passed through -v"
  elif [ -n "$s_hits" ]; then
    fault "a regular expression reaches awk through -v, where awk strips its escapes and the same string read by grep -E keeps them:$s_hits - pass it through the environment and read it with ENVIRON"
  else
    pass "no regex reaches awk through -v ($s_names_n -v names read from the tree) (AA1)"
  fi
fi

# S, behavioural half. Deliberately outside the block above and gated only on
# what it needs itself: a tree that trips the static detector is exactly the
# tree whose stderr is worth reading, and gating this on that one passing is
# what AB1 closed. The sandbox is its own git repository, so this half does
# not need the tree it runs in to be a checkout. (AB1)
if ! command -v jq >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  skip "stop hook stderr silence on an ordinary re-feed (needs jq and git)"
else
  s_tmp="$(mktemp -d)" || s_tmp=""
  if [ -z "$s_tmp" ]; then
    fault "the stop hook stderr fixture could not create its sandbox (mktemp failed)"
  else
    s_hook="$PWD/skills/jeffy/hooks/stop-hook.sh"
    s_proj="$s_tmp/proj"
    mkdir -p "$s_proj/.claude"
    printf 'Do the jeffy iteration now.' > "$s_tmp/prompt.txt"
    printf '# Plan\n\n## Verify command\nCommand: none\n' > "$s_proj/PLAN.md"
    printf '# Backlog\n\n## Now\n- [ ] A1 (Low, docs): x. Acceptance: y.\n\n## Next\n\n## Later\n' > "$s_proj/BACKLOG.md"
    printf '# Journal\n\n## iter 1/5 | SESSAAAA-120000 | 2026-01-01 | A1 | done\n' > "$s_proj/JOURNAL.md"
    printf 'code\n' > "$s_proj/src.txt"
    git -C "$s_proj" init -q >/dev/null 2>&1
    git -C "$s_proj" -c user.email=v@v -c user.name=v add -A >/dev/null 2>&1
    git -C "$s_proj" -c user.email=v@v -c user.name=v commit -qm base >/dev/null 2>&1
    {
      printf -- '---\n'
      printf 'session_id: SESSAAAA-1111-2222-3333-444444444444\n'
      printf 'iteration: 1\nmax_iterations: 5\n'
      printf 'prompt_path: %s\n' "$s_tmp/prompt.txt"
      printf 'focus:\ncompletion_promise: JEFFY CONVERGED\n'
      printf 'started_at: 2026-01-01T12:00:00Z\n'
      printf -- '---\nJeffy loop state.\n'
    } > "$s_proj/.claude/jeffy-loop.local.md"
    printf '{"session_id":"SESSAAAA-1111-2222-3333-444444444444"}' > "$s_tmp/stdin.json"
    CLAUDE_PROJECT_DIR="$s_proj" bash "$s_hook" < "$s_tmp/stdin.json" >"$s_tmp/out.json" 2>"$s_tmp/err.txt"
    if [ -s "$s_tmp/err.txt" ]; then
      fault "the stop hook wrote to stderr on an ordinary re-feed: $(tr '\n' ' ' < "$s_tmp/err.txt")"
    elif ! jq -e '.decision == "block"' "$s_tmp/out.json" >/dev/null 2>&1; then
      fault "the stop hook did not re-feed the control fixture, so its silent stderr proves nothing"
    else
      pass "the stop hook re-feeds an ordinary iteration with stderr silent (AA1)"
    fi
    rm -rf "$s_tmp"
  fi
fi

# V. The shipped Python installer, executed rather than read. Check I2 pairs
#    its version string with pyproject.toml and nothing else in this suite had
#    ever run it, so a user-facing installer carrying the settings.json write
#    path was graded on one string - which is how T1's traceback on a
#    read-only settings.json shipped unseen. Two halves. Every module under
#    src/jeffy_loop compiles, with bytecode redirected into the sandbox so the
#    source tree is left untouched. And main() is driven against a sandbox
#    HOME in the layout the wheel actually ships: the force-include map is
#    read out of pyproject.toml rather than typed here, because a packaging
#    change that moved the skills would otherwise leave this check staging a
#    layout no wheel has, and a map that reads empty is reported rather than
#    passed over. The sandbox seeds the two shapes the installer promises to
#    handle - a 1.2-to-1.14 registration at the 600s timeout the verify bound
#    can exceed, and an unrelated Stop hook - and the assertion is that
#    exactly one jeffy registration survives at 1800s with the stranger
#    intact, unchanged by a second run. python3 is its only gate. (T5)
if ! command -v python3 >/dev/null 2>&1; then
  skip "shipped Python installer runtime (python3 not on PATH)"
else
  # The interpreter the gate found is the one that runs, by absolute path: a
  # sandboxed PATH of /usr/bin:/bin once dropped a python3 living in
  # /usr/local/bin (the official Docker images), a pyenv shim or Homebrew,
  # gated present and then not found, a false red. Windows Python ignores HOME
  # and reads USERPROFILE for Path.home(), so both point at the sandbox; a
  # check that redirected only HOME would install into the real profile.
  v_py="$(command -v python3)"
  v_tmp="$(mktemp -d)" || v_tmp=""
  if [ -z "$v_tmp" ]; then
    fault "the Python installer check could not create its sandbox (mktemp failed)"
  else
    v_mods=0
    for v_m in src/jeffy_loop/*.py; do [ -f "$v_m" ] && v_mods=$((v_mods + 1)); done
    if [ "$v_mods" -eq 0 ]; then
      fault "no Python module found under src/jeffy_loop; the packaged installer this check grades is gone"
    elif v_err="$(PYTHONPYCACHEPREFIX="$v_tmp/pyc" "$v_py" -m py_compile src/jeffy_loop/*.py 2>&1)"; then
      pass "src/jeffy_loop compiles ($v_mods modules, py_compile)"
    else
      echo "$v_err"
      fault "src/jeffy_loop does not compile (py_compile)"
    fi
    v_pairs="$(sed -n '/^\[tool.hatch.build.targets.wheel.force-include\]/,/^\[/p' pyproject.toml \
      | sed -n 's/^"\{0,1\}\([^"=]*\)"\{0,1\}[[:space:]]*=[[:space:]]*"\([^"]*\)"[[:space:]]*$/\1|\2/p')"
    v_stage="$v_tmp/pkg"; v_home="$v_tmp/home"; v_bin="$v_tmp/bin"
    v_profile="$v_home"; command -v cygpath >/dev/null 2>&1 && v_profile="$(cygpath -w "$v_home")"
    mkdir -p "$v_stage/jeffy_loop" "$v_home/.claude" "$v_bin"
    cp src/jeffy_loop/*.py "$v_stage/jeffy_loop/" 2>/dev/null
    v_staged=0
    while IFS='|' read -r v_src v_dst; do
      [ -n "$v_src" ] || continue
      mkdir -p "$v_stage/${v_dst%/*}"
      cp -R "$v_src" "$v_stage/$v_dst" && v_staged=$((v_staged + 1))
    done <<EOF
$v_pairs
EOF
    printf '#!/bin/sh\nexit 0\n' > "$v_bin/claude"; chmod +x "$v_bin/claude"
    printf '#!/bin/sh\nexit 0\n' > "$v_bin/jq"; chmod +x "$v_bin/jq"
    # A Windows Python resolves shutil.which through PATHEXT, so a bare shell
    # script is invisible to it and the installer reported Claude Code missing
    # on the Windows CI leg of 1.26.1; the same stubs as .bat files are what
    # that interpreter finds. Harmless everywhere else.
    printf '@exit /b 0\r\n' > "$v_bin/claude.bat"; printf '@exit /b 0\r\n' > "$v_bin/jq.bat"
    printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"bash \\"%s/.claude/skills/jeffy/hooks/stop-hook.sh\\"","timeout":600}]},{"hooks":[{"type":"command","command":"bash /somewhere/other-hook.sh","timeout":5}]}]}}\n' \
      "$v_home" > "$v_home/.claude/settings.json"
    # Read with the stdlib rather than jq: the Python installer writes this
    # file itself, so the reader has no business depending on a binary the
    # writer never touches.
    v_read='
import json, os, sys
p = os.path.join(sys.argv[1], ".claude", "settings.json")
with open(p, encoding="utf-8") as f:
    s = json.load(f)
stop = s.get("hooks", {}).get("Stop", []) if isinstance(s, dict) else []
hooks = [h for g in stop for h in (g.get("hooks", []) if isinstance(g, dict) else [])]
j = [h for h in hooks if "skills/jeffy/hooks/stop-hook.sh" in str(h.get("command", ""))]
o = [h for h in hooks if "other-hook.sh" in str(h.get("command", ""))]
print("jeffy=%d timeouts=%s other=%d" % (len(j), ",".join(str(h.get("timeout")) for h in j), len(o)))
'
    if [ "$v_staged" -eq 0 ]; then
      fault "pyproject.toml's wheel force-include map read as empty, so this check staged no skills and would pass over a packaging change"
    elif ! HOME="$v_home" USERPROFILE="$v_profile" PATH="$v_bin:$PATH" PYTHONPATH="$v_stage" PYTHONPYCACHEPREFIX="$v_tmp/pyc" \
        "$v_py" -m jeffy_loop.cli install </dev/null >"$v_tmp/install.log" 2>&1; then
      sed -n '1,20p' "$v_tmp/install.log"
      fault "the shipped console script's install exited non-zero against a sandbox HOME (log above)"
    elif [ ! -f "$v_home/.claude/skills/jeffy/hooks/stop-hook.sh" ] || [ ! -f "$v_home/.claude/skills/cancel-jeffy/SKILL.md" ]; then
      fault "the console script's install left the sandbox HOME without the Stop hook or the cancel-jeffy skill"
    else
      v_got="$("$v_py" -c "$v_read" "$v_home" 2>&1)"
      HOME="$v_home" USERPROFILE="$v_profile" PATH="$v_bin:$PATH" PYTHONPATH="$v_stage" PYTHONPYCACHEPREFIX="$v_tmp/pyc" \
        "$v_py" -m jeffy_loop.cli install </dev/null >"$v_tmp/install2.log" 2>&1
      v_again="$("$v_py" -c "$v_read" "$v_home" 2>&1)"
      if [ "$v_got" != "jeffy=1 timeouts=1800 other=1" ]; then
        fault "the console script's install did not leave one Stop hook registration at the 1800s timeout with the unrelated hook intact: $v_got"
      elif [ "$v_again" != "$v_got" ]; then
        fault "a second install changed the registration ($v_got then $v_again); the installer is not idempotent"
      else
        pass "the shipped console script installs into a sandbox HOME ($v_got), is idempotent on a second run, and staged $v_staged force-include pairs read from pyproject"
      fi
    fi
    # An upgrade, not a fresh install: a copy over an existing file keeps that
    # file's mode, so a host first installed before 1.26.11 kept the hook
    # libraries at 644 and their bare-path calls returned 126. Every installed
    # hook script is set back to 644 and the install run again. A filesystem
    # that cannot clear the bit (NTFS under Git Bash) cannot show the defect,
    # and says so rather than passing.
    v_hooks="$v_home/.claude/skills/jeffy/hooks"
    if [ -f "$v_hooks/lib/quiet-verify.sh" ]; then
      find "$v_hooks" -type f -name '*.sh' -exec chmod 644 {} +
      if [ -x "$v_hooks/lib/quiet-verify.sh" ]; then
        skip "console script upgrade restores the hook scripts' exec bit (this filesystem does not clear it)"
      else
        HOME="$v_home" USERPROFILE="$v_profile" PATH="$v_bin:$PATH" PYTHONPATH="$v_stage" PYTHONPYCACHEPREFIX="$v_tmp/pyc"           "$v_py" -m jeffy_loop.cli install </dev/null >"$v_tmp/install3.log" 2>&1
        v_noexec="$(find "$v_hooks" -type f -name '*.sh' ! -perm -u+x | sed "s|^$v_hooks/||" | tr '
' ' ')"
        if [ -z "$v_noexec" ]; then
          pass "the console script's install over a 644 install leaves every hook script executable"
        else
          fault "the console script's install over an existing install left hook scripts without the exec bit: $v_noexec"
        fi
      fi
    fi
    # A linked settings.json stays a link and keeps its mode through the rename.
    v_dot="$v_tmp/dotfile.json"
    printf '{"model": "opus"}\n' > "$v_dot"; chmod 640 "$v_dot"
    rm -f "$v_home/.claude/settings.json"
    ln -s "$v_dot" "$v_home/.claude/settings.json" 2>/dev/null || true
    if [ ! -L "$v_home/.claude/settings.json" ]; then
      skip "console script keeps a linked settings.json (this filesystem made no symlink)"
    else
      HOME="$v_home" USERPROFILE="$v_profile" PATH="$v_bin:$PATH" PYTHONPATH="$v_stage" PYTHONPYCACHEPREFIX="$v_tmp/pyc" "$v_py" -m jeffy_loop.cli install </dev/null >"$v_tmp/link.log" 2>&1
      if [ -L "$v_home/.claude/settings.json" ] && grep -qF 'stop-hook.sh' "$v_dot" && [ -n "$(find "$v_dot" -perm 640)" ]; then
        pass "the console script writes through a linked settings.json and keeps its mode"
      else
        cat "$v_tmp/link.log"; fault "the console script replaced a linked settings.json or changed its mode"
      fi
    fi
    # A home whose path holds a dollar sign: the written command runs under a
    # shell, so the sign is escaped, and the installer reads its own escaped
    # registration back as live on the second run rather than adding a twin.
    # The token is read back through bash the way Claude Code runs it. A
    # Windows Python writes CRLF into the pipe, and Git Bash strips only the
    # final pair from a substitution, so the two-line answer keeps a CR on its
    # first line and the count read "1\r" on the Windows CI leg of 1.27.0.
    v_cmd='
import json, os, sys
p = os.path.join(sys.argv[1], ".claude", "settings.json")
with open(p, encoding="utf-8") as f:
    s = json.load(f)
stop = s.get("hooks", {}).get("Stop", []) if isinstance(s, dict) else []
hooks = [h for g in stop for h in (g.get("hooks", []) if isinstance(g, dict) else [])]
j = [str(h.get("command", "")) for h in hooks if "skills/jeffy/hooks/stop-hook.sh" in str(h.get("command", ""))]
print(len(j))
print(j[0] if j else "")
'
    v_dl="$v_tmp/d\$ollar"; v_dl_profile="$v_dl"; v_dl_mixed="$v_dl"
    if command -v cygpath >/dev/null 2>&1; then v_dl_profile="$(cygpath -w "$v_dl")"; v_dl_mixed="$(cygpath -m "$v_dl")"; fi
    mkdir -p "$v_dl/.claude"
    for v_i in 1 2; do
      HOME="$v_dl" USERPROFILE="$v_dl_profile" PATH="$v_bin:$PATH" PYTHONPATH="$v_stage" PYTHONPYCACHEPREFIX="$v_tmp/pyc" \
        "$v_py" -m jeffy_loop.cli install </dev/null >"$v_tmp/dollar$v_i.log" 2>&1
    done
    v_dl_out="$("$v_py" -c "$v_cmd" "$v_dl" 2>&1 | tr -d '\r')"
    v_dl_n="${v_dl_out%%$'\n'*}"; v_dl_cmd="${v_dl_out#*$'\n'}"
    if [ "$v_dl_n" = 1 ] && grep -qF 'already registered' "$v_tmp/dollar2.log" \
      && [ "$(bash -c "printf '%s' $(printf '%s' "${v_dl_cmd#bash }")")" = "$v_dl_mixed/.claude/skills/jeffy/hooks/stop-hook.sh" ]; then
      pass "the console script escapes a dollar in the home path, so the shell reads the real path, and reads it back as live"
    else
      cat "$v_tmp/dollar2.log"; fault "the console script registered a command the shell reads as another path, or re-added it: $v_dl_n registration(s), $v_dl_cmd"
    fi
    # `jeffy version` names an installed engine that is not the package's: the
    # packaged pair agree and the sandbox install matches (control, exit 0),
    # then the installed hook's JEFFY_VERSION is set to 0.0.0 and the command
    # exits 2 naming it. -S keeps a jeffy-loop installed on this host out of
    # metadata.version, so the package version read is the staged tree's own.
    v_vhook="$v_home/.claude/skills/jeffy/hooks/stop-hook.sh"
    HOME="$v_home" USERPROFILE="$v_profile" PYTHONPATH="$v_stage" PYTHONPYCACHEPREFIX="$v_tmp/pyc" \
      "$v_py" -S -m jeffy_loop.cli version >"$v_tmp/version0.out" 2>"$v_tmp/version0.err"; v_v0=$?
    sed 's/^JEFFY_VERSION=.*/JEFFY_VERSION="0.0.0"/' "$v_vhook" > "$v_tmp/hook.edit" && cat "$v_tmp/hook.edit" > "$v_vhook"
    if ! grep -q '^JEFFY_VERSION="0.0.0"' "$v_vhook"; then
      fault "the version check could not set the installed engine to 0.0.0 (the edit landed nothing)"
    else
      HOME="$v_home" USERPROFILE="$v_profile" PYTHONPATH="$v_stage" PYTHONPYCACHEPREFIX="$v_tmp/pyc" \
        "$v_py" -S -m jeffy_loop.cli version >"$v_tmp/version1.out" 2>"$v_tmp/version1.err"; v_v1=$?
      if [ "$v_v0" -eq 0 ] && [ "$v_v1" -eq 2 ] && grep -qF 'the installed engine is 0.0.0, not ' "$v_tmp/version1.err"; then
        pass "jeffy version exits 0 when the installed engine matches the package and 2 naming an installed engine of 0.0.0"
      else
        cat "$v_tmp/version0.out" "$v_tmp/version0.err" "$v_tmp/version1.out" "$v_tmp/version1.err"
        fault "jeffy version did not report the installed engine (control exit $v_v0, mismatch exit $v_v1)"
      fi
    fi
    rm -rf "$v_tmp"; v_tmp=""
  fi
fi

# V2. `jeffy uninstall` is the other half of the shipped console script's
#     user-facing surface, and check V drives only install. Uninstall rewrites
#     the user's ~/.claude/settings.json and rmtree's two directories beneath
#     it, so the property worth grading is what it leaves behind rather than
#     what it removes: the Jeffy registration gone, and an unrelated Stop
#     hook, an unrelated PreToolUse entry and unrelated top-level keys all
#     intact. The sandbox seeds the post-install state directly instead of
#     running install first, because that contract is about the state and not
#     about how it was reached, and because check V already grades the install
#     path; uninstall is dispatched before the packaged-skills lookup, so it
#     needs neither the force-include staging nor the claude and jq stubs that
#     check V builds. The fixture is read back before the command runs, since
#     an assertion over a sandbox that was never seeded passes by vacuity.
#     python3 is its only gate and the interpreter is taken by absolute path,
#     both for the reasons check V records. (U3 of run 04244cbe)
if ! command -v python3 >/dev/null 2>&1; then
  skip "shipped Python installer uninstall path (python3 not on PATH)"
else
  u_py="$(command -v python3)"
  u_tmp="$(mktemp -d)" || u_tmp=""
  if [ -z "$u_tmp" ]; then
    fault "the uninstall check could not create its sandbox (mktemp failed)"
  else
    u_stage="$u_tmp/pkg"; u_home="$u_tmp/home"
    u_profile="$u_home"; command -v cygpath >/dev/null 2>&1 && u_profile="$(cygpath -w "$u_home")"
    mkdir -p "$u_stage/jeffy_loop" "$u_home/.claude/skills/jeffy/hooks" "$u_home/.claude/skills/cancel-jeffy"
    cp src/jeffy_loop/*.py "$u_stage/jeffy_loop/" 2>/dev/null
    printf '#!/usr/bin/env bash\nexit 0\n' > "$u_home/.claude/skills/jeffy/hooks/stop-hook.sh"
    printf 'placeholder\n' > "$u_home/.claude/skills/cancel-jeffy/SKILL.md"
    printf '{"model":"opus","env":{"FOO":"bar"},"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"bash /somewhere/pre.sh"}]}],"Stop":[{"hooks":[{"type":"command","command":"bash \\"%s/.claude/skills/jeffy/hooks/stop-hook.sh\\"","timeout":1800}]},{"hooks":[{"type":"command","command":"bash /somewhere/other-hook.sh","timeout":5}]}]}}\n' \
      "$u_home" > "$u_home/.claude/settings.json"
    # Read with the stdlib, for check V's reason: the installer writes this
    # file itself, so the reader has no business needing a binary the writer
    # never touches. Every preserved shape is printed, not just the Stop list,
    # because a writer that dropped the top-level keys would otherwise pass.
    u_read='
import json, os, sys
p = os.path.join(sys.argv[1], ".claude", "settings.json")
with open(p, encoding="utf-8") as f:
    s = json.load(f)
h = s.get("hooks", {}) if isinstance(s, dict) else {}
stop = h.get("Stop", []) if isinstance(h, dict) else []
hooks = [x for g in stop for x in (g.get("hooks", []) if isinstance(g, dict) else [])]
j = [x for x in hooks if "skills/jeffy/hooks/stop-hook.sh" in str(x.get("command", ""))]
o = [x for x in hooks if "other-hook.sh" in str(x.get("command", ""))]
pre = h.get("PreToolUse", []) if isinstance(h, dict) else []
print("jeffy=%d other=%d pre=%d model=%s env=%s" % (len(j), len(o), len(pre), s.get("model"), (s.get("env") or {}).get("FOO")))
'
    u_want="jeffy=0 other=1 pre=1 model=opus env=bar"
    u_before="$("$u_py" -c "$u_read" "$u_home" 2>&1)"
    if [ "$u_before" != "jeffy=1 other=1 pre=1 model=opus env=bar" ]; then
      fault "the uninstall check's own fixture did not read back as seeded ($u_before), so nothing it asserts below would mean anything"
    elif ! HOME="$u_home" USERPROFILE="$u_profile" PYTHONPATH="$u_stage" PYTHONPYCACHEPREFIX="$u_tmp/pyc" \
        "$u_py" -m jeffy_loop.cli uninstall </dev/null >"$u_tmp/uninstall.log" 2>&1; then
      sed -n '1,20p' "$u_tmp/uninstall.log"
      fault "the shipped console script's uninstall exited non-zero against a sandbox HOME (log above)"
    else
      u_after="$("$u_py" -c "$u_read" "$u_home" 2>&1)"
      u_left=0
      [ -e "$u_home/.claude/skills/jeffy" ] && u_left=$((u_left + 1))
      [ -e "$u_home/.claude/skills/cancel-jeffy" ] && u_left=$((u_left + 1))
      if [ "$u_after" != "$u_want" ]; then
        fault "uninstall left the wrong settings.json behind ($u_after, wanted $u_want): the Jeffy registration must be gone and the unrelated Stop hook, the PreToolUse entry and the top-level keys intact"
      elif [ "$u_left" -ne 0 ]; then
        fault "uninstall left $u_left of the two skill directories under the sandbox HOME"
      else
        pass "the shipped console script's uninstall removes both skills and only the Jeffy Stop hook ($u_after)"
      fi
    fi
    rm -rf "$u_tmp"; u_tmp=""
  fi
fi

# X. The rule census. Every refusal and every run ending the Stop hook can
#    state carries a name of its own, written at the site as the first
#    argument of one of four helpers, and `stop-hook.sh --rules` prints the
#    list from the hook's own source. The names key the fire log, so a site
#    with no name fires unseen and a name on two sites counts two rules as
#    one. The census reads the hook's text outside its helper block and
#    outside comments: no line there assigns a message to `violation`
#    directly, every call of a site helper names a literal slug, no slug is
#    written twice, and the state file is removed outside jeffy_end_run only
#    at a counted set of places. The synthetic hooks come first, because a
#    census that cannot fail proves nothing about the real one.
ri_sites() { # $1 a stop hook; its lines outside the helper block and outside comments, numbered
  grep -n '' "$1" | sed '/^[0-9]*:# rule helpers: begin$/,/^[0-9]*:# rule helpers: end$/d' | grep -vE '^[0-9]+:[[:space:]]*#'
}
ri_ids() { # $1 a stop hook; the literal rule id at every site, one per line
  ri_sites "$1" | grep -oE '[^A-Za-z0-9_]jeffy_(refuse|rule_msg|end_run|rule_fire|rule_declare) [a-z0-9]+(-[a-z0-9]+)+ ' | awk '{ print $2 }'
}
ri_census_fault() { # $1 a stop hook, $2 how many places may remove the state file outside jeffy_end_run (default 0); prints the first fault, or nothing
  local ri_hit ri_k
  # The one assignment allowed outside the helpers is the empty reset.
  ri_hit="$(ri_sites "$1" | sed -E 's/violation=""([[:space:];]|$)/\1/g' \
    | grep -E '[^A-Za-z0-9_]violation\+?=|printf -v violation([^A-Za-z0-9_]|$)' | head -n 1)"
  [ -z "$ri_hit" ] || { printf 'line %s assigns violation without a rule\n' "${ri_hit%%:*}"; return 0; }
  # A run ending that states a rule goes through jeffy_end_run, which is the
  # one place that names it and removes the state file. Every other removal
  # is counted, so a new ending cannot join them unseen.
  # shellcheck disable=SC2016  # the pattern is hook source, read literally
  ri_hit="$(ri_sites "$1" | grep -F 'rm -f "$state"' | cut -d: -f1 | tr '\n' ' ')"
  ri_k="$(printf '%s' "$ri_hit" | wc -w | tr -d '[:space:]')"
  [ "$ri_k" -eq "${2:-0}" ] || { printf '%s place(s) remove the state file outside jeffy_end_run (line %s), where %s are known\n' "$ri_k" "${ri_hit% }" "${2:-0}"; return 0; }
  ri_hit="$(ri_sites "$1" | grep -E '[^A-Za-z0-9_]jeffy_(refuse|rule_msg|end_run|rule_fire|rule_declare) ' \
    | grep -vE '[^A-Za-z0-9_]jeffy_(refuse|rule_msg|end_run|rule_fire|rule_declare) [a-z0-9]+(-[a-z0-9]+)+ ' | head -n 1)"
  [ -z "$ri_hit" ] || { printf 'line %s calls a rule helper without a literal rule id\n' "${ri_hit%%:*}"; return 0; }
  ri_hit="$(ri_ids "$1" | sort | uniq -d | head -n 1)"
  [ -z "$ri_hit" ] || { printf 'rule id %s names two sites\n' "$ri_hit"; return 0; }
  return 0
}
ri_tmp="$(mktemp -d)" || ri_tmp=""
if [ -z "$ri_tmp" ]; then
  fault "the rule census fixture could not create its sandbox (mktemp failed)"
else
  # shellcheck disable=SC2016  # the fixture lines are hook source, written literally
  printf '%s\n' '#!/usr/bin/env bash' '# rule helpers: begin' 'jeffy_refuse() { violation="$2"; violation_rule="$1"; }' \
    'jeffy_end_run() { jeffy_rule_fire "$1" end; exit 0; }' '# rule helpers: end' 'violation=""' \
    '  jeffy_refuse one-rule "first"' '  # jeffy_refuse commented-out "x"' 'jeffy_end_run two-rule "second"' \
    '[ -n "$v" ] && jeffy_refuse_from "$v"' 'cf="$(jeffy_rule_msg three-rule "third | piped")"' \
    'jeffy_rule_fire four-rule end' '[ -z "$violation" ] && echo ok' > "$ri_tmp/clean.sh"
  cp "$ri_tmp/clean.sh" "$ri_tmp/dup.sh"; printf '%s\n' 'jeffy_rule_msg dup-id "a"' '  jeffy_refuse dup-id "b"' >> "$ri_tmp/dup.sh"
  cp "$ri_tmp/clean.sh" "$ri_tmp/bare.sh"; printf '%s\n' '  violation="bare text"' >> "$ri_tmp/bare.sh"
  # shellcheck disable=SC2016
  { cp "$ri_tmp/clean.sh" "$ri_tmp/var.sh"; printf '%s\n' 'jeffy_refuse "$var" "text"' >> "$ri_tmp/var.sh"; }
  # Four more ways to write a refusal past the helpers, and a run ending that
  # removes the state file itself.
  ri_forms_missed=""
  ri_i=0
  # shellcheck disable=SC2016
  for ri_form in '  violation=$msg' "  violation='single quoted'" '  violation+=" and more"' '  printf -v violation "%s" "$msg"'; do
    ri_i=$((ri_i + 1))
    cp "$ri_tmp/clean.sh" "$ri_tmp/form$ri_i.sh"; printf '%s\n' "$ri_form" >> "$ri_tmp/form$ri_i.sh"
    ri_census_fault "$ri_tmp/form$ri_i.sh" | grep -qF 'assigns violation without a rule' || ri_forms_missed="$ri_forms_missed [$ri_form]"
  done
  # shellcheck disable=SC2016
  { cp "$ri_tmp/clean.sh" "$ri_tmp/ending.sh"; printf '%s\n' '  echo "the run ends here" >&2' '  rm -f "$state"' '  exit 0' >> "$ri_tmp/ending.sh"; }
  if ri_census_fault "$ri_tmp/dup.sh" | grep -qxF 'rule id dup-id names two sites' \
    && ri_census_fault "$ri_tmp/bare.sh" | grep -qF 'assigns violation without a rule' \
    && [ -z "$ri_forms_missed" ] \
    && ri_census_fault "$ri_tmp/var.sh" | grep -qF 'without a literal rule id' \
    && ri_census_fault "$ri_tmp/ending.sh" | grep -qF '1 place(s) remove the state file outside jeffy_end_run' \
    && [ -z "$(ri_census_fault "$ri_tmp/ending.sh" 1)" ] \
    && [ -z "$(ri_census_fault "$ri_tmp/clean.sh")" ] \
    && [ "$(ri_ids "$ri_tmp/clean.sh" | sort | tr '\n' ' ')" = "four-rule one-rule three-rule two-rule " ]; then
    pass "the rule census refuses a shared id, an assignment past the helpers in any form, an id that is not literal and an ending that removes the state file itself, and accepts a clean hook"
  else
    ri_census_fault "$ri_tmp/dup.sh"; ri_census_fault "$ri_tmp/bare.sh"; ri_census_fault "$ri_tmp/var.sh"; ri_census_fault "$ri_tmp/ending.sh"; ri_census_fault "$ri_tmp/clean.sh"
    echo "assignment forms the census missed:${ri_forms_missed:- none}"
    fault "the rule census accepted a shared id, an assignment past the helpers, an id that is not literal or an ending of its own, or refused a clean hook"
  fi
  rm -rf "$ri_tmp"
fi
ri_hook="skills/jeffy/hooks/stop-hook.sh"
# The three places that remove the state file without jeffy_end_run: the
# fault block that names helper-missing itself, the accepted close, and the
# spent budget, whose refusal fires as a declaration. The temp-file fault was
# the fourth until it was routed through jeffy_end_run, which is what gave it a
# rule name; a fourth here again is a run ending that names nothing.
ri_known=3
ri_fault="$(ri_census_fault "$ri_hook" "$ri_known")"
ri_listed="$(bash "$ri_hook" --rules 2>/dev/null < /dev/null)"
ri_n="$(printf '%s\n' "$ri_listed" | grep -c .)"
if [ -n "$ri_fault" ]; then
  fault "the stop hook's rule census: $ri_fault"
elif [ "$ri_n" -eq 0 ] || [ "$ri_listed" != "$(ri_ids "$ri_hook" | sort)" ]; then
  fault "stop-hook.sh --rules prints $ri_n name(s), which is not the list of its own refusal and run-ending sites"
else
  pass "the stop hook names $ri_n refusal and run-ending sites, each once, and removes the state file itself at $ri_known known places"
fi
# The enumeration the published claim needs, which the census above does
# not give it. The claim in docs/usage.md is that every refusal and every run
# ending has a name and that each stating appends a fire line, and the census
# reads naming at helper call sites only - so a run ending that calls no
# helper satisfied it by construction, which is how the temp-file fault ended
# runs namelessly for a release. The set of paths that end the run is derived
# here, and it has exactly two shapes: a jeffy_end_run call, which names its
# rule and fires in the one helper that does both, and a removal of the state
# file on its own, which is named above and counted. Every member of the
# first shape is listed with its rule, so one added without a name cannot
# hide, and the behaviour behind the second shape is driven by scenario
# rather than read - the helper-missing ending in the hb_ block, the accepted
# close and the spent budget in the rv_ block.
ri_end_ids="$(ri_sites "$ri_hook" | grep -oE '[^A-Za-z0-9_]jeffy_end_run [a-z0-9]+(-[a-z0-9]+)+ ' | awk '{ print $2 }' | sort)"
ri_end_n="$(printf '%s\n' "$ri_end_ids" | grep -c .)"
# A jeffy_end_run whose first argument is not a literal slug is already a
# fault above; what this adds is that every slug it does name is a name the
# engine lists, so the two enumerations cannot disagree.
ri_end_unlisted="$(printf '%s\n' "$ri_end_ids" | while IFS= read -r ri_e; do
  [ -n "$ri_e" ] || continue
  printf '%s\n' "$ri_listed" | grep -qxF -- "$ri_e" || printf '%s ' "$ri_e"
done)"
if [ "$ri_end_n" -ge 7 ] && [ -z "$ri_end_unlisted" ] \
  && printf '%s\n' "$ri_end_ids" | grep -qxF temp-file-unavailable \
  && printf '%s\n' "$ri_end_ids" | grep -qxF prompt-missing; then
  pass "every one of the $ri_end_n run endings that go through jeffy_end_run names a rule the engine lists, the temp-file fault among them"
else
  printf 'endings=%s unlisted=[%s]\n%s\n' "$ri_end_n" "$ri_end_unlisted" "$ri_end_ids"
  fault "a run ending through jeffy_end_run names no rule the engine lists, or the enumeration lost a member"
fi

# The other half: the claim covers every run ending the hook *states*, not
# only the ones that reach jeffy_end_run, and three sites announced an ending
# with no name at all for a release because nothing read them. Every line that
# announces one is required to carry either a jeffy_end_run call or a literal
# `(rule ` of its own. Read rather than driven, with the driven set named in
# the scenarios above and below; what this adds is that a fourth nameless
# ending cannot be written without a fault.
ri_say="$(ri_sites "$ri_hook" \
  | grep -E 'ending the (run|loop)|not re-feeding|does not converge' \
  | grep -vE 'jeffy_end_run |\(rule ' | head -n 3)"
ri_say_n="$(ri_sites "$ri_hook" | grep -cE 'ending the (run|loop)|not re-feeding|does not converge')"
# A name the hook declares and never fires is legal and disclosed; the set of
# them is asserted, so a second one cannot appear unremarked.
ri_declared="$(ri_sites "$ri_hook" | grep -oE '[^A-Za-z0-9_]jeffy_rule_declare [a-z0-9]+(-[a-z0-9]+)+ ' | awk '{ print $2 }' | sort -u | tr '\n' ' ' | sed 's/ *$//')"
if [ -z "$ri_say" ] && [ "$ri_say_n" -ge 10 ] && [ "$ri_declared" = "jq-missing" ]; then
  pass "all $ri_say_n lines announcing a run ending name a rule, and the one name the hook declares without recording is jq-missing, above the session check"
else
  printf 'announcing=%s declared=[%s]\n%s\n' "$ri_say_n" "$ri_declared" "$ri_say"
  fault "a line announcing a run ending names no rule, or the declared-but-unrecorded set is not exactly jq-missing"
fi

# K. The check count the published pages state is a floor this run clears,
#    on every host. Two published claims are machine-checked: the converged
#    and language totals against the eval table (check J), and this count.
#    Those two are the numbers this project publishes outside the repository;
#    every other figure in the pages is ordinary prose and should be read as
#    such. PLAN.md's Derived and settled numbers section holds the full
#    enumeration.
#    The pages say "at least N on each of Linux, Windows and macOS", because
#    no single exact count exists: a host without shellcheck, timeout(1),
#    PowerShell or cygpath runs fewer checks than one that has them. The
#    earlier form asserted an exact count, only in a maintainer tree with
#    PowerShell, so it skipped on every CI leg while the pages named a number
#    macOS never ran (VB-1). This form has no gate: every host that runs the
#    suite compares its own count with the marker, and a host that runs fewer
#    goes red instead of leaving the sentence false for it.
#    Every marker, never the first: reading one with head -n 1 leaves a second
#    marker free to state a different number. (M1) Both pages must carry one,
#    and an opening tag whose body is not "**N behavioural checks**" is a
#    marker nothing reads, so it faults rather than vanishing from the set.
#    Prints the fault, or nothing when the floor holds.
cc_floor_fault() { # $1 checks run, this one included; $2.. the pages
  local cc_ran="$1" cc_page cc_open cc_good cc_nums
  shift
  for cc_page in "$@"; do
    cc_open="$(grep -o '<!-- count:checks -->' "$cc_page" 2>/dev/null | grep -c .)"
    cc_good="$(grep -o '<!-- count:checks -->\*\*[0-9][0-9]* behavioural checks\*\*<!-- /count -->' "$cc_page" 2>/dev/null | grep -c .)"
    if [ "$cc_open" -eq 0 ]; then
      printf '%s\n' "$cc_page carries no <!-- count:checks -->**N behavioural checks**<!-- /count --> marker; the floor it publishes is then an untracked claim"
      return 0
    elif [ "$cc_open" -ne "$cc_good" ]; then
      printf '%s\n' "$cc_page opens $cc_open count:checks marker(s) but only $cc_good read as **N behavioural checks**; an unparseable marker is a number nothing checks"
      return 0
    fi
  done
  cc_nums="$(grep -oh '<!-- count:checks -->\*\*[0-9][0-9]* behavioural checks\*\*<!-- /count -->' "$@" \
    | tr -dc '0-9\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
  if [ "${cc_nums#* }" != "$cc_nums" ]; then
    printf '%s\n' "the published pages state the behavioural check floor as [$cc_nums]; their count:checks markers disagree, so no single number is published"
  elif [ "$cc_ran" -lt "$cc_nums" ]; then
    printf '%s\n' "this host ran $cc_ran behavioural checks, below the floor of $cc_nums the published pages promise on every host; lower the marker or restore the checks in the same commit"
  fi
  return 0
}
cc_pages=(README.md docs/how-it-works.md)

# K's own fixtures, ahead of K so that K stays the last check and the count
# it compares is final. Synthetic pages, a synthetic count.
cc_tmp="$(mktemp -d)" || cc_tmp=""
if [ -z "$cc_tmp" ]; then
  fault "the check-count floor fixture could not create its sandbox (mktemp failed)"
else
  printf 'passes at least <!-- count:checks -->**10 behavioural checks**<!-- /count --> on each host.\n' > "$cc_tmp/a.md"
  cp "$cc_tmp/a.md" "$cc_tmp/b.md"
  printf 'held to <!-- count:checks -->**11 behavioural checks**<!-- /count --> here.\n' > "$cc_tmp/eleven.md"
  printf 'no marker on this page.\n' > "$cc_tmp/none.md"
  printf 'held to <!-- count:checks -->**ten behavioural checks**<!-- /count --> here.\n' > "$cc_tmp/word.md"
  cc_low="$(cc_floor_fault 9 "$cc_tmp/a.md" "$cc_tmp/b.md")"
  if printf '%s' "$cc_low" | grep -qF 'ran 9 behavioural checks, below the floor of 10' \
    && cc_floor_fault 10 "$cc_tmp/a.md" "$cc_tmp/eleven.md" | grep -qF 'markers disagree' \
    && cc_floor_fault 99 "$cc_tmp/a.md" "$cc_tmp/none.md" | grep -qF 'none.md carries no' \
    && cc_floor_fault 99 "$cc_tmp/a.md" "$cc_tmp/word.md" | grep -qF 'unparseable marker'; then
    pass "check K's comparison refuses a marker above the count naming both numbers, and refuses disagreeing, missing and unparseable markers"
  else
    printf '%s\n' "$cc_low"
    fault "check K's comparison accepted a marker above the count, or disagreeing, missing or unparseable markers"
  fi
  if [ -z "$(cc_floor_fault 10 "$cc_tmp/a.md" "$cc_tmp/b.md")" ] \
    && [ -z "$(cc_floor_fault 11 "$cc_tmp/a.md" "$cc_tmp/b.md")" ]; then
    pass "check K's comparison accepts a count at the marker and a count above it (control)"
  else
    fault "check K's comparison refused a count at or above the marker"
  fi
  rm -rf "$cc_tmp"
fi

cc_stray="$(grep -l '<!-- count:checks -->' "${pub_docs[@]}" 2>/dev/null | grep -vxF -e README.md -e docs/how-it-works.md | tr '\n' ' ')"
cc_fault="$(cc_floor_fault "$((ok_n + 1))" "${cc_pages[@]}")"
if [ -n "$cc_stray" ]; then
  fault "a count:checks marker is published on a page check K does not read: $cc_stray"
elif [ -n "$cc_fault" ]; then
  fault "$cc_fault"
else
  pass "published check count is a floor this host clears ($((ok_n + 1)) ran, this check included)"
fi

echo ""
if [ "$skip_n" -gt 0 ]; then
  echo "$skip_n check(s) did not run on this host, and a check that did not run covers nothing:"
  printf '%s' "$skipped" | sed 's/^/  - /'
  echo ""
fi
if [ "$fail" -eq 0 ]; then
  echo "All checks passed ($ok_n ran, $skip_n skipped)."
  exit 0
fi
echo "Validation failed ($ok_n ran, $skip_n skipped)."
exit 1
