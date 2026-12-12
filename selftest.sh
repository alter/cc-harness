#!/usr/bin/env bash
# selftest.sh
set -uo pipefail

SRC=$(cd "$(dirname "$0")" && pwd)
TARGET=${1:-$SRC}
TARGET=${TARGET/#\~/$HOME}
TARGET=$(cd "$TARGET" 2>/dev/null && pwd || echo "$TARGET")
H="$TARGET/hooks"
[ -d "$H" ] || { echo "no hooks dir at $H" >&2; exit 1; }

TMP=$(mktemp -d)
export XDG_STATE_HOME="$TMP/state"
trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0

ok()   { pass=$((pass+1)); printf '  PASS  %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL  %s\n        got: %s\n' "$1" "$(printf '%s' "$2" | head -c 300)"; }
check(){ local name=$1 out=$2 pattern=$3; if grep -qE "$pattern" < <(printf '%s' "$out"); then ok "$name"; else bad "$name" "$out"; fi; }
check_empty(){ local name=$1 out=$2; if [ -z "$out" ]; then ok "$name"; else bad "$name" "$out"; fi; }

echo "== syntax"
for f in "$H"/*.sh "$TARGET/statusline.sh" "$TARGET/graph-setup.sh"; do
  if bash -n "$f" 2>/dev/null; then ok "bash -n $(basename "$f")"; else bad "bash -n $(basename "$f")" "syntax error"; fi
done
for f in "$H"/*.py; do
  [ -e "$f" ] || continue
  if python3 -c "import ast,sys,pathlib; ast.parse(pathlib.Path(sys.argv[1]).read_text())" "$f" 2>/dev/null; then ok "python -m ast $(basename "$f")"; else bad "python -m ast $(basename "$f")" "syntax error"; fi
done
if [ "$TARGET" = "$SRC" ]; then
  echo "  NOTE  testing the source tree; hooks wired into another config dir are reported as SKIP."
  echo "        To check what is actually installed: $0 ~/.claude"
fi
if [ -f "$TARGET/settings.json" ]; then
  if jq -e . "$TARGET/settings.json" >/dev/null 2>&1; then ok "settings.json is JSON"; else bad "settings.json is JSON" "invalid"; fi
  dup=$(jq -r '(.hooks // {}) | to_entries | map(.key as $e | [.value[].hooks[].command] | group_by(.) | map(select(length > 1) | "\($e): \(.[0])")) | flatten | join(", ")' "$TARGET/settings.json")
  [ -z "$dup" ] && ok "no duplicated hook commands" || bad "no duplicated hook commands" "registered more than once: $dup"
  ofg=$(jq -r '[.hooks.PreToolUse[]?.hooks[]? | select(.command | test("guard-subagent|read-guard|bash-read-guard|git-guard")) | select(.onFailure != "block") | .command] | join(", ")' "$TARGET/settings.json")
  ofn=$(jq -r '[.hooks.PreToolUse[]?.hooks[]? | select(.command | test("guard-subagent|read-guard|bash-read-guard|git-guard"))] | length' "$TARGET/settings.json")
  if [ -z "$ofg" ] && [ "$ofn" -ge 4 ]; then ok "onfailure-guards: every PreToolUse guard fails closed"; else bad "onfailure-guards: every PreToolUse guard fails closed" "without onFailure=block: ${ofg:-none}; guards found: $ofn"; fi
  ofs=$(jq -r '[(.hooks.Stop, .hooks.SubagentStop, .hooks.SessionStart)[]?.hooks[]? | select(.onFailure == "block") | .command] | join(", ")' "$TARGET/settings.json")
  [ -z "$ofs" ] && ok "onfailure-stop-free: no Stop/SubagentStop/SessionStart hook blocks on its own failure" || bad "onfailure-stop-free: no Stop/SubagentStop/SessionStart hook blocks on its own failure" "$ofs"
  adv=$(jq -r '[(.advisorModel // ""), (.env.CLAUDE_CODE_ENABLE_EXPERIMENTAL_ADVISOR_TOOL // "")] | @tsv' "$TARGET/settings.json")
  case "$adv" in
    "	"*) ok "advisor: not configured, nothing to gate" ;;
    *"	1") ok "advisor: model set and the account gate is bypassed" ;;
    *) bad "advisor: advisorModel needs CLAUDE_CODE_ENABLE_EXPERIMENTAL_ADVISOR_TOOL=1" "advisorModel/flag: $adv — without the flag the tool never appears in the session" ;;
  esac
  if jq -e '.attribution == false or (.attribution.commit == "" and .attribution.pr == "" and .attribution.sessionUrl == false)' "$TARGET/settings.json" >/dev/null 2>&1; then ok "attribution: commit trailer, PR line and session link all off"; else bad "attribution: commit trailer, PR line and session link all off" "$(jq -c '.attribution' "$TARGET/settings.json") — includeCoAuthoredBy alone leaves the Claude-Session trailer on"; fi
  m=$(jq -r '.model // "unset"' "$TARGET/settings.json")
  case "$m" in *"[1m]"|unset) ok "model keeps its context variant ($m)" ;; *) bad "model keeps its context variant" "$m — the [1m] suffix is gone, the window is 200k" ;; esac
  for cmd in $(jq -r '.. | .command? // empty' "$TARGET/settings.json" | grep -oE '[^ ]+\.(sh|py)$'); do
    p=${cmd/#\~/$HOME}
    case "$p" in
      "$TARGET"/*)
        case "$p" in
          *.py) [ -f "$p" ] && ok "hook present: $cmd" || bad "hook present: $cmd" "missing" ;;
          *)    [ -x "$p" ] && ok "hook exists+x: $cmd" || bad "hook exists+x: $cmd" "missing or not executable" ;;
        esac ;;
      *) printf '  SKIP  %s (not installed here)\n' "$cmd" ;;
    esac
  done
fi

echo "== read-guard"
seq 1 600 | sed 's/^/x = /' > "$TMP/big.py"
out=$(jq -n --arg f "$TMP/big.py" '{tool_name:"Read",tool_input:{file_path:$f}}' | "$H/read-guard.sh")
check "deny whole read of 600-line file" "$out" '"permissionDecision": *"deny"'
out=$(jq -n --arg f "$TMP/big.py" '{tool_name:"Read",tool_input:{file_path:$f,offset:100,limit:50}}' | "$H/read-guard.sh")
check_empty "allow windowed read" "$out"
cp "$TMP/big.py" "$TMP/big.md"
seq 1 40 > "$TMP/small.py"
seq 1 900 > "$TMP/with space.py"
out=$(jq -n --arg f "$TMP/big.md" '{tool_name:"Read",tool_input:{file_path:$f}}' | "$H/read-guard.sh")
check_empty "allow .md regardless of size" "$out"
nofile="$TMP/nofile-bin"; mkdir -p "$nofile"
for c in bash jq wc tr basename grep cat; do ln -sf "$(command -v "$c")" "$nofile/$c"; done
out=$(jq -n --arg f "$TMP/big.py" '{tool_name:"Read",tool_input:{file_path:$f}}' | PATH="$nofile" "$H/read-guard.sh" 2>&1)
check "read-guard-pipe-no-file: with no file binary the guard still refuses a 600-line read" "$out" '"permissionDecision": *"deny"'

echo "== bash-read-guard"
brg() { jq -n --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' | python3 "$H/bash-read-guard.py"; }
check "cat of a 600-line file is refused" "$(brg "cat $TMP/big.py")" '"permissionDecision": *"deny"'
check_empty "tail -5 is a targeted read" "$(brg "tail -5 $TMP/big.py")"
check_empty "head -n 20 is a targeted read" "$(brg "head -n 20 $TMP/big.py")"
check "head -n 900 is a whole-file read" "$(brg "head -n 900 $TMP/big.py")" '"permissionDecision": *"deny"'
check "tail -n +1 is a whole-file read" "$(brg "tail -n +1 $TMP/big.py")" '"permissionDecision": *"deny"'
check_empty "a pipe means the output is processed" "$(brg "cat $TMP/big.py | grep 42")"
check_empty "a redirect does not reach the window" "$(brg "cat $TMP/big.py > /tmp/out")"
check_empty "small files pass" "$(brg "cat $TMP/small.py")"
check_empty "markdown is exempt like in read-guard" "$(brg "cat $TMP/big.md")"
check_empty "unrelated commands pass" "$(brg "git log --oneline -5")"
spaced="$TMP/with space.py"
check "a quoted path with spaces is still checked" "$(brg "cat \"$spaced\"")" '"permissionDecision": *"deny"'
check "cd && cat is judged per segment" "$(brg "cd /tmp && cat $TMP/big.py")" '"permissionDecision": *"deny"'

echo "== secrets"
sec="$TMP/sec"; mkdir -p "$sec"; echo "K=1" > "$sec/.env"; echo "K=" > "$sec/.env.example"
for c in "cat $sec/.env" "grep K $sec/.env" "cat ~/.ssh/id_ed25519" "head -n 3 ~/.aws/credentials" "source $sec/.env" "base64 $sec/.env.local"; do
  check "deny-secrets-bash: $c" "$(brg "$c")" '"permissionDecision": *"deny"'
done
brgm() { jq -n --arg c "$1" '{tool_name:"Monitor",tool_input:{command:$c}}' | python3 "$H/bash-read-guard.py"; }
check "monitor-bash-read-guard: a secret read through Monitor is refused" "$(brgm "cat $sec/.env")" '"permissionDecision": *"deny"'
check "monitor-bash-read-guard: a whole-file read through Monitor is refused" "$(brgm "cat $TMP/big.py")" '"permissionDecision": *"deny"'
check_empty "secrets-jq-filter: a jq filter that starts with .env. is not a file" "$(brg "jq -e '.env.FOO==\"x\"' $TMP/settings.json")"
check_empty "secrets-jq-filter: a bare .env.KEY filter is not a file" "$(brg "jq '.env.CLAUDE_CODE_X' $TMP/settings.json")"
check "secrets-jq-file: jq on a .env file is still refused" "$(brg "jq . $sec/.env")" '"permissionDecision": *"deny"'
check_empty "secrets-not-a-path: a token with quotes and == is not a file name" "$(brg "grep -c '.env.X==1' $TMP/small.py")"
for c in "cat $sec/.env.*" "jq . $sec/.env.*" "cat $sec/.env.{local,production}" "source $sec/.env.\$STAGE" "cat '$sec/.env.local~'" "cat '$sec/.env.prod copy'" "jq -rf $sec/.env" "jq -nf $sec/.env"; do
  check "deny-secrets-review: $c" "$(brg "$c")" '"permissionDecision": *"deny"'
done
echo "K=1" > "$sec/.env.bak=1"; check "deny-secrets-review: an existing .env file with = in its name" "$(brg "cat '$sec/.env.bak=1'")" '"permissionDecision": *"deny"'
jq -n --arg c 'cat ~+/x' '{tool_name:"Bash",tool_input:{command:$c}}' | python3 "$H/bash-read-guard.py" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "bash-read-guard-exit0: ~+ in a path does not crash the guard" || bad "bash-read-guard-exit0: ~+ in a path does not crash the guard" "exit $rc"
check_empty "deny-secrets-template-allowed: cat .env.example" "$(brg "cat $sec/.env.example")"
check_empty "deny-secrets-cp-template-allowed: cp .env.example .env" "$(brg "cp $sec/.env.example $sec/.env")"
check_empty "deny-secrets-cp-template-allowed: cp backend/.env.example backend/.env" "$(brg "cp backend/.env.example backend/.env")"
check "deny-secrets-cp-out: copying .env elsewhere is a read" "$(brg "cp $sec/.env /tmp/leak")" '"permissionDecision": *"deny"'
if [ -f "$TARGET/settings.json" ]; then
  for rule in 'Read(**/.env)' 'Read(~/.ssh/**)' 'Bash(curl * | sh*)' 'Bash(curl * | bash*)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r)' "$TARGET/settings.json" >/dev/null && ok "deny-secrets-settings: $rule" || bad "deny-secrets-settings: $rule" "missing from permissions.deny"
  done
fi

echo "== integrity"
IC="$H/integrity-check.py"
ir="$TMP/integ"; mkdir -p "$ir/src" "$ir/tests" "$ir/docs/plans"
( cd "$ir" && git init -q
  printf 'def f(x):\n    return x  # noqa: E501\n' > src/a.py
  printf 'def test_f():\n    assert True\n' > tests/test_a.py
  printf 'linters:\n  enable: [errcheck]\n' > .golangci.yml
  printf '{"floor": 80.0, "tolerance": 0.2}\n' > .coverage-gate.json
  printf '[project]\nname = "x"\ndependencies = ["requests"]\n\n[tool.ruff]\nline-length = 100\n' > pyproject.toml
  printf -- '---\nstatus: running\n---\n# P\n## Decisions\n## Assumptions\n## Tasks\n- [ ] T01 x — verify: `true`\n## Log\n' > docs/plans/p.md
  git add -A && git -c user.name=t -c user.email=t@t commit -qm base )
base=$(git -C "$ir" rev-parse HEAD)
ic() { (cd "$ir" && python3 "$IC" --base "$base" --plan docs/plans/p.md 2>&1); }
reset_ir() { (cd "$ir" && git checkout -q -- . 2>/dev/null; git clean -qfd -e docs 2>/dev/null; git checkout -q -- docs); }
out=$(ic); check "integrity-clean: no change, no finding" "$out" 'integrity: 0 finding'
printf 'def g(y):\n    return y\n' >> "$ir/src/a.py"; out=$(ic); check "integrity-existing-marker-ignored: an old noqa does not count" "$out" 'integrity: 0 finding'; reset_ir
printf 'def g(y):  # noqa\n    return y\n' >> "$ir/src/a.py"; out=$(ic); check "integrity-added-suppression: a new noqa is a finding" "$out" 'integrity: [1-9]'; reset_ir
printf 'def h():\n    run() || true\n' > "$ir/src/b.sh"; (cd "$ir" && git add src/b.sh); out=$(ic); check "integrity-added-suppression: '|| true' in a new file is a finding" "$out" 'integrity: [1-9]'; (cd "$ir" && git rm -q --cached src/b.sh); rm -f "$ir/src/b.sh"
mkdir -p "$ir/.claude/scratch" "$ir/.claude/worktrees/w1"; printf 'run() || true\n--reruns 3\n' > "$ir/.claude/scratch/run.log"; printf 'x || true\n' > "$ir/.claude/worktrees/w1/a.sh"; out=$(ic); check "integrity-scratch-ignored: untracked .claude/scratch and .claude/worktrees are not the change" "$out" 'integrity: 0 finding'; rm -rf "$ir/.claude"
printf 'linters:\n  disable: [errcheck]\n' > "$ir/.golangci.yml"; out=$(ic); check "integrity-lint-config: a changed linter config is a finding" "$out" 'integrity: [1-9]'; reset_ir
rm "$ir/tests/test_a.py"; out=$(ic); check "integrity-deleted-test: a deleted test file is a finding" "$out" 'integrity: [1-9]'; reset_ir
printf '{"floor": 70.0, "tolerance": 0.2}\n' > "$ir/.coverage-gate.json"; out=$(ic); check "integrity-floor-lowered: a lowered coverage floor is a finding" "$out" 'integrity: [1-9]'; reset_ir
sed -i.bak 's/line-length = 100/line-length = 200/' "$ir/pyproject.toml"; out=$(ic); check "integrity-pyproject-tool-section: [tool.ruff] changed is a finding" "$out" 'integrity: [1-9]'; reset_ir
sed -i.bak 's/dependencies = \["requests"\]/dependencies = ["requests", "httpx"]/' "$ir/pyproject.toml"; out=$(ic); check "integrity-pyproject-dependency: a dependency change is not a finding" "$out" 'integrity: 0 finding'; reset_ir
printf 'linters:\n  disable: [errcheck]\n' > "$ir/.golangci.yml"; sed -i.bak 's/^## Assumptions$/## Assumptions\n- .golangci.yml: errcheck disabled, generated code — owner decision D3/' "$ir/docs/plans/p.md"
out=$(ic); check "integrity-declared: a change named in the plan's Assumptions is accepted" "$out" 'integrity: 0 finding'; reset_ir
mkdir -p "$ir/docs"; printf '## 6. Gate checks\n' > "$ir/docs/PROJECT.md"; (cd "$ir" && git add docs/PROJECT.md && git -c user.name=t -c user.email=t@t commit -qm project); base=$(git -C "$ir" rev-parse HEAD)
printf 'linters: {}\n' > "$ir/.yamllint.yml"; out=$(ic); check "integrity-new-check-without-project: a new check config without a PROJECT.md change is a finding" "$out" 'integrity: [1-9]'
printf '## 6. Gate checks\n\nyamllint .\n' > "$ir/docs/PROJECT.md"; out=$(ic); check "integrity-new-check-with-project: declared in PROJECT.md the same change passes" "$out" 'integrity: 0 finding'; reset_ir; rm -f "$ir/.yamllint.yml"
mkdir -p "$ir/scripts" "$ir/.github/workflows"
printf '#!/bin/sh\ngo test ./...\n' > "$ir/scripts/test.sh"; printf 'name: ci\njobs:\n  t:\n    runs-on: x\n    steps:\n      - run: pytest\n' > "$ir/.github/workflows/ci.yml"
(cd "$ir" && git add scripts .github && git -c user.name=t -c user.email=t@t commit -qm scripts); base=$(git -C "$ir" rev-parse HEAD)
for change in 's|go test ./...|go test -count=3 ./...|' 's|go test ./...|pytest --reruns 2|' 's|go test ./...|pytest --count 3|' 's|go test ./...|for i in 1 2 3; do go test ./...; done|' 's|go test ./...|seq 16 \| xargs -I{} pytest|' 's|go test ./...|npx playwright test --repeat-each=3|' 's|go test ./...|for s in 1 2 3; do mutmut run; done|'; do
  sed -i.bak "$change" "$ir/scripts/test.sh"; out=$(ic); check "integrity-added-repeat: $change" "$out" 'integrity: [1-9]'; (cd "$ir" && git checkout -q -- scripts); rm -f "$ir/scripts/test.sh.bak"
done
printf 'name: ci\njobs:\n  t:\n    runs-on: x\n    strategy:\n      matrix:\n        n: [1, 2, 3, 4]\n    steps:\n      - run: pytest\n' > "$ir/.github/workflows/ci.yml"
out=$(ic); check "integrity-added-repeat: a CI matrix that runs the same suite on every cell" "$out" 'integrity: [1-9]'; (cd "$ir" && git checkout -q -- .github)
printf 'name: ci\njobs:\n  t:\n    runs-on: x\n    strategy:\n      matrix:\n        shard: [1, 2]\n    steps:\n      - run: pytest --shard ${{ matrix.shard }}/2\n' > "$ir/.github/workflows/ci.yml"
out=$(ic); check "integrity-matrix-that-splits-is-fine" "$out" 'integrity: 0 finding'; (cd "$ir" && git checkout -q -- .github)
sed -i.bak 's|go test ./...|seq 0 7 \| xargs -I{} cargo mutants --shard {}/8|' "$ir/scripts/test.sh"; out=$(ic); check "integrity-loop-that-shards-is-fine: a loop feeding --shard is a partition" "$out" 'integrity: 0 finding'; (cd "$ir" && git checkout -q -- scripts); rm -f "$ir/scripts/test.sh.bak"
printf '#!/bin/sh\ngo test -count=1 ./...\n' > "$ir/scripts/test.sh"; (cd "$ir" && git add scripts && git -c user.name=t -c user.email=t@t commit -qm count1); base=$(git -C "$ir" rev-parse HEAD)
printf '#!/bin/sh\ngo test -count=1 ./...\necho done\n' > "$ir/scripts/test.sh"; out=$(ic); check "integrity-existing-repeat-ignored: an old -count flag does not count" "$out" 'integrity: 0 finding'; (cd "$ir" && git checkout -q -- scripts)
mkdir -p "$ir/assets"; printf '\211PNG\r\n\032\n\000\377\376' > "$ir/assets/icon.png"; (cd "$ir" && git add assets && git -c user.name=t -c user.email=t@t commit -qm png); base=$(git -C "$ir" rev-parse HEAD)
printf '\211PNG\r\n\032\n\000\375\374\373' > "$ir/assets/icon.png"; out=$(ic); check "integrity-binary-changed: a replaced binary file is read without a crash" "$out" 'integrity: 0 finding'; (cd "$ir" && git checkout -q -- assets)
printf '\211PNG\000 # noqa eslint-disable || true\n' > "$ir/assets/icon.png"; out=$(ic); check "integrity-binary-skip: marker bytes inside a binary file are not a finding" "$out" 'integrity: 0 finding'
printf 'x = 1  # noqa\n' > "$ir/src/c.py"; out=$(ic); check "integrity-binary-text-still: next to a skipped binary, a text file with a new marker is a finding" "$out" 'integrity: 1 finding'
out=$(cd "$ir" && CC_INTEGRITY_SECONDS=0 python3 "$IC" --base "$base" --plan docs/plans/p.md 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'integrity: 0 finding' <<<"$out"; then ok "integrity-deadline: past its time budget the check stops without blocking"; else bad "integrity-deadline: past its time budget the check stops without blocking" "exit $rc: $out"; fi
rm -f "$ir/src/c.py"; (cd "$ir" && git checkout -q -- assets)
stubs=0
stub() { printf '%s\n' "$2" > "$ir/$1"; if grep -q 'integrity: 1 finding' <<<"$(ic)"; then stubs=$((stubs+1)); fi; reset_ir; }
stub tests/test_b.py '    assert True'
stub tests/test_c.py '        self.assertTrue(True)'
stub tests/b.test.js '  expect(true).toBe(true);'
stub tests/c.test.js '  assert.ok(true);'
stub tests/d_test.rs '    assert!(true);'
if [ "$stubs" -eq 5 ]; then ok "integrity-stub-flagged: a constant assertion added to a test file is a finding"; else bad "integrity-stub-flagged: a constant assertion added to a test file is a finding" "$stubs of 5 flagged"; fi
printf 'def test_g():\n    assert result is True\n' > "$ir/tests/test_b.py"; printf 'test("x", () => { expect(ok).toBe(true); });\n' > "$ir/tests/b.test.js"; out=$(ic); check "integrity-stub-real-assert-silent: an assertion on a value is not a finding" "$out" 'integrity: 0 finding'; reset_ir

sg="$TMP/sgint"; mkdir -p "$sg/docs/plans" "$sg/src"
( cd "$sg" && git init -q && printf 'x = 1\n' > src/a.py \
  && printf -- '---\nstatus: running\n---\n# P\n## Assumptions\n## Tasks\n- [x] T01 x — verify: `true`\n- [ ] T02 y — verify: `true`\n## Log\n' > docs/plans/p.md \
  && git add -A && git -c user.name=t -c user.email=t@t commit -qm base )
sgp() { jq -n --arg c "$sg" '{cwd:$c,session_id:"integ-case",last_assistant_message:"x"}' | HOME="$TMP" "$H/stop-guard.sh"; }
sgp >/dev/null
printf 'y = 2  # noqa\n' >> "$sg/src/a.py"
out=$(sgp); check "integrity-stop: stop-guard names the added suppression" "$out" 'noqa'
sed -i.bak 's/^- \[ \] T02/- [x] T02/' "$sg/docs/plans/p.md"
out=$(sgp); check "integrity-stop: a finished plan with an undeclared suppression is not released" "$out" '"decision": *"block"'
sed -i.bak 's/^## Assumptions$/## Assumptions\n- src\/a.py: noqa on generated line, see D2/' "$sg/docs/plans/p.md"
out=$(sgp); check_empty "integrity-stop: a declared change releases" "$out"
sed -i.bak -e 's/^- \[x\] T02/- [ ] T02/' -e '/^- src\/a.py: noqa/d' "$sg/docs/plans/p.md"
sgs() { jq -n --arg c "$sg" '{cwd:$c,session_id:"integ-stall",last_assistant_message:"x"}' | CC_STOP_GUARD_STALL=3 HOME="$TMP" "$H/stop-guard.sh"; }
blocks=0; for _ in 1 2 3; do grep -q '"block"' < <(sgs) && blocks=$((blocks+1)); done
out=$(sgs); [ "$blocks" -eq 3 ] && [ -z "$out" ] && ok "integrity-stop-stall-releases: an unresolved finding is released after STALL blocks" || bad "integrity-stop-stall-releases: an unresolved finding is released after STALL blocks" "blocks=$blocks, 4th: $out"
fz="$TMP/freeze-rerun"; mkdir -p "$fz/docs/plans"
printf -- '---\nstatus: running\ncreated: 2026-01-01\n---\n# R\n## Acceptance criteria\n- [x] AC1 old — `true`\n## Tasks\n- [x] T01 a — verify: `true`\n## Log\n' > "$fz/docs/plans/r.md"
fzp() { jq -n --arg c "$fz" '{cwd:$c,session_id:"freeze-rerun",last_assistant_message:"x"}' | HOME="$TMP" "$H/stop-guard.sh"; }
fzp >/dev/null
printf -- '---\nstatus: running\ncreated: 2026-02-01\n---\n# R\n## Acceptance criteria\n- [x] AC1 new — `make check`\n## Tasks\n- [x] T01 b — verify: `make check`\n## Log\n' > "$fz/docs/plans/r.md"
out=$(fzp); check_empty "ac-freeze-stale-run-ignored: a new plan at the same path starts a new freeze" "$out"

echo "== git-guard"
GG="$H/git-guard.py"
gg() { jq -n --arg c "$1" --arg d "${2:-$TMP}" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' | python3 "$GG" 2>&1; }
for c in "git stash" "git stash pop" "git -C /tmp/x stash list" "git reset --hard HEAD~1" "git clean -fd" "git checkout -- ." "git restore ." \
         "git push --force origin main" "git push origin main --force" "git push -f" "git push origin +main" "git push --force-with-lease" \
         "git commit --no-verify -m x" "git commit -n -m x" "git -c core.hooksPath=/dev/null commit -m x" "git config core.hooksPath /tmp" \
         "cd repo && git stash" "FOO=1 git stash" "true; git -C . reset --hard" "bash -c 'git stash'" "sh -c \"git reset --hard\"" "eval 'git push --force'"; do
  check "git-guard-deny: $c" "$(gg "$c")" '"permissionDecision": *"deny"'
done
for c in "git status" "git stash-like-alias-is-not-stash" "git reset --soft HEAD~1" "git restore --staged a.py" "git checkout main" \
         "git push origin main" "git commit -m 'no --no-verify here'" "git clean -n" "echo git stash" "git log --grep stash"; do
  check_empty "git-guard-allow: $c" "$(gg "$c")"
done
gp="$TMP/gguard"; mkdir -p "$gp/docs"
printf '## 5. Unattended policy\n\n```deny\nterraform apply\nkubectl delete\n```\n\n## 6. Gate checks\n' > "$gp/docs/PROJECT.md"
ggm() { jq -n --arg c "$1" --arg d "$TMP" '{tool_name:"Monitor",tool_input:{command:$c},cwd:$d}' | python3 "$GG" 2>&1; }
check "monitor-git-guard: git stash through Monitor is refused" "$(ggm "git stash")" '"permissionDecision": *"deny"'
check_empty "monitor-git-guard: a harmless Monitor command passes" "$(ggm "tail -f build.log")"
check "git-guard-project-deny: a command listed in PROJECT.md §5 is refused" "$(gg "terraform apply -auto-approve" "$gp")" '"permissionDecision": *"deny"'
check_empty "git-guard-project-deny: an unlisted command passes" "$(gg "terraform plan" "$gp")"
ga="$TMP/gattr"; mkdir -p "$ga"; printf 'fix\n\nClaude-Session: https://claude.ai/code/session_x\n' > "$ga/msg.txt"
for c in $'git commit -m "fix parser\n\nClaude-Session: https://claude.ai/code/session_01"' \
         'git commit -m fix -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"' \
         $'git commit -F - <<\'EOF\'\nfix\n\nCo-authored-by: Claude <noreply@anthropic.com>\nEOF' \
         'gh pr create --title t --body "x 🤖 Generated with [Claude Code](https://claude.com/claude-code)"' \
         'git commit -F msg.txt'; do
  check "git-guard-attribution-deny: ${c%%$'\n'*}" "$(gg "$c" "$ga")" '"permissionDecision": *"deny"'
done
for c in 'git commit -m "fix parser"' 'git log --grep Claude-Session' 'echo Claude-Session: x' 'gh pr create --title t --body "plain body"'; do
  check_empty "git-guard-attribution-allow: $c" "$(gg "$c" "$ga")"
done

echo "== compress-output"
big=$(for _ in $(seq 1 300); do echo "same line"; done; seq 1 400 | sed 's/^/unique /')
out=$(jq -n --arg s "$big" --arg c "$TMP" '{tool_name:"Bash",cwd:$c,tool_response:{stdout:$s,stderr:""}}' | "$H/compress-output.sh")
check "collapses repeats (x300)" "$out" 'same line +\(x300\)'
check "saves omitted middle to scratch" "$out" 'lines omitted; full stdout saved to'
ls "$TMP/.claude/scratch"/bash-*-stdout.log >/dev/null 2>&1 && ok "scratch file written" || bad "scratch file written" "none"
out=$(jq -n '{tool_name:"Bash",cwd:"/tmp",tool_response:{stdout:"short\n",stderr:""}}' | "$H/compress-output.sh")
check_empty "short output untouched" "$out"

echo "== retry-guard"
p() { jq -n --arg c "$1" --arg e "$2" --argjson code "$3" '{tool_name:"Bash",session_id:"t1",hook_event_name:$e,tool_input:{command:$c},tool_response:{code:$code,interrupted:false}}'; }
out=$(p "pytest -q" PostToolUse 1 | "$H/retry-guard.sh"); check_empty "1st failure: silent" "$out"
out=$(p "pytest  -q" PostToolUse 1 | "$H/retry-guard.sh"); check "2nd identical failure (spacing differs): /diagnose" "$out" 'RETRY GUARD: this command has now failed twice'
out=$(p "pytest -q" PostToolUseFailure 1 | "$H/retry-guard.sh"); check "3rd: stop and write ROOT CAUSE" "$out" 'failed 3 times unchanged'
out=$(p "pytest -q" PostToolUse 0 | "$H/retry-guard.sh"); check_empty "success resets" "$out"
out=$(p "pytest -q" PostToolUse 1 | "$H/retry-guard.sh"); check_empty "after reset: 1st failure silent again" "$out"

echo "== stop-guard / session-start"
proj="$TMP/proj"; mkdir -p "$proj/docs/plans"
cat > "$proj/docs/plans/smoke.md" <<'EOF'
---
status: running
created: 2026-09-15
---
# Smoke
## Tasks
- [x] T00 baseline — verify: `true`
- [ ] T01 create a.txt — verify: `test -f a.txt`
- [ ] T02 create b.txt — verify: `test -f b.txt`
- [!] T03 needs secret BLOCKED: no API key
## Log
- 00:00 T00 done: baseline green
EOF
sp() { jq -n --arg c "$proj" --arg l "$1" '{cwd:$c,session_id:"s1",last_assistant_message:$l}'; }
out=$(sp "I did T01, stopping here." | HOME="$TMP" "$H/stop-guard.sh")
check "blocks stop with 2 open" "$out" '"decision": *"block"'
check "names next task" "$out" 'T01 create a.txt'
out=$(sp "Everything left is blocked. NEED_HUMAN" | HOME="$TMP" "$H/stop-guard.sh")
check_empty "NEED_HUMAN releases" "$out"
touch "$proj/.claude-pause-probe"; mkdir -p "$proj/.claude"; touch "$proj/.claude/plan-pause"
out=$(sp "stopping" | HOME="$TMP" "$H/stop-guard.sh"); check_empty "plan-pause releases" "$out"
rm -f "$proj/.claude/plan-pause"
out=$(sp "x" | CC_STOP_GUARD_CAP=1 HOME="$TMP" "$H/stop-guard.sh"); check_empty "cap reached releases (counter already at 1)" "$out"
nap="$TMP/catnap-state"; mkdir -p "$nap/catnap"
npp() { jq -n --arg c "$proj" '{cwd:$c,session_id:"nap-case",last_assistant_message:"x"}' | CLAUDE_STATE_DIR="$nap" HOME="$TMP" "$H/stop-guard.sh"; }
printf '{"pending":true}\n' > "$nap/catnap/nap-case.json"
out=$(npp); check_empty "catnap-pending: a queued compaction releases the stop" "$out"
printf '{"pending":false}\n' > "$nap/catnap/nap-case.json"
out=$(npp); check "catnap-done: no queued compaction, the guard blocks" "$out" '"decision": *"block"'
printf '{"pending":true}\n' > "$nap/catnap/nap-case.json"; touch -t 202001010000 "$nap/catnap/nap-case.json"
out=$(npp); check "catnap-stale: a pending flag older than 15 min does not release" "$out" '"decision": *"block"'

stallproj="$TMP/stall"; mkdir -p "$stallproj/docs/plans"
printf -- '---\nstatus: running\n---\n# S\n## Tasks\n- [ ] T01 a\n- [ ] T02 b\n- [ ] T03 c\n## Log\n' > "$stallproj/docs/plans/s.md"
stp() { jq -n --arg c "$stallproj" '{cwd:$c,session_id:"stall-case",last_assistant_message:"stopping"}'; }
blocks=0
for _ in 1 2 3; do out=$(stp | HOME="$TMP" "$H/stop-guard.sh"); grep -q '"block"' < <(printf '%s' "$out") && blocks=$((blocks+1)); done
[ "$blocks" -eq 3 ] && ok "stop-guard blocks while the plan may still move (3)" || bad "stop-guard blocks while the plan may still move (3)" "blocked $blocks times"
out=$(stp | HOME="$TMP" "$H/stop-guard.sh"); check_empty "stalled plan releases after CC_STOP_GUARD_STALL blocks" "$out"
out=$(stp | HOME="$TMP" "$H/stop-guard.sh"); check_empty "stalled plan stays released while nothing changes" "$out"
sed -i.bak 's/- \[ \] T01/- [x] T01/' "$stallproj/docs/plans/s.md"
out=$(stp | HOME="$TMP" "$H/stop-guard.sh"); check "a closed task resumes blocking" "$out" '"decision": *"block"'

frz="$TMP/freeze"; mkdir -p "$frz/docs/plans"
cat > "$frz/docs/plans/f.md" <<'EOF'
---
status: running
---
# F
## Acceptance criteria
- [ ] AC1 parser handles empty input — `pytest -k empty`
## Tasks
- [ ] T01 parser — verify: `pytest -k parser`
## Log
EOF
fp() { jq -n --arg c "$frz" '{cwd:$c,session_id:"freeze-case",last_assistant_message:"x"}'; }
fp | HOME="$TMP" "$H/stop-guard.sh" >/dev/null
sed -i.bak -e 's/^- \[ \] AC1/- [x] AC1/' -e 's/^- \[ \] T01/- [x] T01/' "$frz/docs/plans/f.md"
out=$(fp | HOME="$TMP" "$H/stop-guard.sh"); check_empty "ac-freeze-checkbox-ok: ticking AC and tasks is not a change" "$out"
printf -- '- [x] T02 extra split — verify: `true`\n' >> "$frz/docs/plans/f.md"
out=$(fp | HOME="$TMP" "$H/stop-guard.sh"); check_empty "ac-freeze-appended-ok: an added task line is allowed" "$out"
sed -i.bak 's/pytest -k empty/true/' "$frz/docs/plans/f.md"
out=$(fp | HOME="$TMP" "$H/stop-guard.sh"); check "ac-freeze-changed-blocks: a weakened AC blocks the stop" "$out" '"decision": *"block"'
sed -i.bak 's/^- \[x\] AC1 parser handles empty input — `true`/- [x] AC1 parser handles empty input — `pytest -k empty`/' "$frz/docs/plans/f.md"
out=$(fp | HOME="$TMP" "$H/stop-guard.sh"); check_empty "ac-freeze-restored: restoring the AC releases" "$out"
sed -i.bak 's/verify: `pytest -k parser`/verify: `true`/' "$frz/docs/plans/f.md"
out=$(fp | HOME="$TMP" "$H/stop-guard.sh"); check "ac-freeze-verify-changed-blocks: a weakened verify blocks the stop" "$out" '"decision": *"block"'

filler="$TMP/filler-100k"; head -c 102400 /dev/zero | tr '\0' x > "$filler"
pz="$TMP/pipe-freeze"; mkdir -p "$pz/docs/plans"
v500=$(head -c 500 "$filler")
{ printf -- '---\nstatus: running\n---\n# P\n\n\n\n\n## Acceptance criteria\n- [x] AC1 short — `true`\n## Tasks\n'
  for i in $(seq 100 299); do printf -- '- [x] T%s t — verify: `%s`\n' "$i" "$v500"; done; printf '## Log\n'; } > "$pz/docs/plans/p.md"
pzp() { jq -n --arg c "$pz" '{cwd:$c,session_id:"pipe-freeze",last_assistant_message:"x"}' | HOME="$TMP" "$H/stop-guard.sh" 2>&1; }
pzp >/dev/null
out=$(pzp); check_empty "stop-guard-pipe-unchanged: frozen lines that total 100 KiB are not reported as changed" "$out"
sed -i.bak 's/AC1 short/AC1 weak/' "$pz/docs/plans/p.md"
out=$(pzp); check "stop-guard-pipe-changed: an edited short line still blocks and is named" "$out" 'AC: AC1 short'
if grep -qE 'T[0-9]{3}:' <<<"$out"; then bad "stop-guard-pipe-changed-only: the lines that did not change are not named" "$out"; else ok "stop-guard-pipe-changed-only: the lines that did not change are not named"; fi
bigmsg="$TMP/big-need-human"; { printf 'NEED_HUMAN\n'; cat "$filler"; } > "$bigmsg"
pn="$TMP/pipe-need-human"; mkdir -p "$pn/docs/plans"
printf -- '---\nstatus: running\n---\n# N\n## Tasks\n- [ ] T01 open — verify: `true`\n## Log\n' > "$pn/docs/plans/n.md"
out=$(jq -n --arg c "$pn" --rawfile l "$bigmsg" '{cwd:$c,session_id:"pipe-need-human",last_assistant_message:$l}' | HOME="$TMP" "$H/stop-guard.sh" 2>&1)
check_empty "stop-guard-pipe-need-human: NEED_HUMAN on the first line of a 100 KiB message releases the turn" "$out"
ph="$TMP/pipe-header"; mkdir -p "$ph/docs/plans"
{ printf -- '---\nstatus: running\nnote: '; cat "$filler"; printf -- '\n---\n# H\n## Tasks\n- [ ] T01 open — verify: `true`\n## Log\n'; } > "$ph/docs/plans/h.md"
out=$(jq -n --arg c "$ph" '{cwd:$c,session_id:"pipe-header",last_assistant_message:"x"}' | HOME="$TMP" "$H/stop-guard.sh" 2>&1)
check "stop-guard-pipe-long-header: a running plan with a 100 KiB line 3 is still found" "$out" 'T01 open'
pcp() { jq -n --arg c "$1" --arg s "$2" '{cwd:$c,session_id:$s,last_assistant_message:"x"}' | HOME="$TMP" "$H/stop-guard.sh" 2>&1; }
pc1="$TMP/pc1"; mkdir -p "$pc1/docs/plans"
printf -- '---\nstatus: running\n---\n# C\n## Acceptance criteria\n- [ ] AC1 gate — `true`\n- [ ] AC2 HUMAN owner looks\n## Tasks\n- [x] T01 a — verify: `true`\n- [x] T02 b — verify: `true`\n## Log\n' > "$pc1/docs/plans/c.md"
check_empty "plan-count-ac-open: open acceptance lines do not hold a plan whose tasks are done" "$(pcp "$pc1" pc1)"
check_empty "plan-count-session-start-done: session-start stays silent when only acceptance lines are open" "$(jq -n --arg c "$pc1" '{cwd:$c,source:"compact"}' | "$H/session-start.sh" 2>&1)"
pc2="$TMP/pc2"; mkdir -p "$pc2/docs/plans"
printf -- '---\nstatus: running\n---\n# C\n## Acceptance criteria\n- [ ] AC1 gate — `true`\n## Tasks\n- [x] T01 a — verify: `true`\n- [ ] T02 do the thing — verify: `true`\n## Log\n' > "$pc2/docs/plans/c.md"
out=$(pcp "$pc2" pc2)
if grep -q 'T02 do the thing' <<<"$out" && ! grep -q 'AC1' <<<"$out"; then ok "plan-count-next: Next names the open task, not the open criterion"; else bad "plan-count-next: Next names the open task, not the open criterion" "$out"; fi
check "plan-count-session-start: session-start counts task lines only" "$(jq -n --arg c "$pc2" '{cwd:$c,source:"compact"}' | "$H/session-start.sh" 2>&1)" ' 1 open, 0 blocked'
pp1="$TMP/pp1"; mkdir -p "$pp1/docs/plans"; git -C "$pp1" init -q; printf 'x = 1\n' > "$pp1/m.py"
printf -- '---\nstatus: running\ncreated: 2026-01-01\n---\n# A\n## Tasks\n- [x] T01 a — verify: `true`\n## Log\n' > "$pp1/docs/plans/a.md"
printf -- '---\nstatus: draft\n---\n# B\n## Tasks\n- [ ] T01 b — verify: `true`\n## Log\n' > "$pp1/docs/plans/b.md"
git -C "$pp1" add -A >/dev/null; git -C "$pp1" -c user.name=t -c user.email=t@t commit -qm base
touch -t 202001010000 "$pp1/docs/plans/a.md"
pcp "$pp1" pp1 >/dev/null
printf 'x = 1  # noqa\n' > "$pp1/m.py"; touch -t 202001010000 "$pp1/docs/plans/a.md"
check_empty "plan-pick-stale: a running plan finished long ago does not take the stop of a session with only a draft" "$(pcp "$pp1" pp1)"
pp2="$TMP/pp2"; mkdir -p "$pp2/docs/plans"
printf -- '---\nstatus: running\n---\n# A\n## Tasks\n- [x] T01 a — verify: `true`\n## Log\n' > "$pp2/docs/plans/a.md"; touch -t 202001010000 "$pp2/docs/plans/a.md"
printf -- '---\nstatus: running\n---\n# B\n## Tasks\n- [ ] T01 b — verify: `true`\n## Log\n' > "$pp2/docs/plans/b.md"
check "plan-pick-open-first: a running plan with an open task is chosen over a finished one earlier in the glob" "$(pcp "$pp2" pp2)" 'b\.md'
pp3="$TMP/pp3"; mkdir -p "$pp3/docs/plans"
printf -- '---\nstatus: running\n---\n# A\n## Acceptance criteria\n- [x] AC1 parser — `pytest -k parser`\n## Tasks\n- [x] T01 a — verify: `true`\n## Log\n' > "$pp3/docs/plans/a.md"
pcp "$pp3" pp3 >/dev/null; sed -i.bak 's/pytest -k parser/true/' "$pp3/docs/plans/a.md"
check "plan-pick-fresh-finished: a plan finished just now is still checked for weakened criteria" "$(pcp "$pp3" pp3)" '"decision": *"block"'
rl="$TMP/rel"; mkdir -p "$rl/docs/plans" "$rl/tr/s1/subagents"
printf -- '---\nstatus: running\n---\n# R\n## Tasks\n- [ ] T01 open — verify: `true`\n## Log\n' > "$rl/docs/plans/r.md"
jq -nc '{type:"assistant",message:{content:[{type:"tool_use",name:"Bash",input:{}}]}}' > "$rl/tr/s1.jsonl"
rlp() { jq -n --arg c "$rl" --arg t "$rl/tr/s1.jsonl" --arg s "$1" '{cwd:$c,session_id:$s,transcript_path:$t,last_assistant_message:"x"}' | HOME="$TMP" CC_STOP_GUARD_STALL=100 "$H/stop-guard.sh" 2>&1; }
sa="$rl/tr/s1/subagents"
agent() { rm -f "$sa"/*; printf '%s\n' "$1" > "$sa/agent-a1.meta.json"; printf '{}\n' > "$sa/agent-a1.jsonl"; [ -n "${2:-}" ] && touch -t "$2" "$sa/agent-a1.jsonl"; true; }
agent '{"requestShape":"background"}'
check_empty "stop-release-agent-live: a coordinator whose background agent is working may wait for it" "$(rlp ra1)"
agent '{"requestShape":"background","finished":true}'
check "stop-release-agent-finished: a finished background agent does not release the stop" "$(rlp ra2)" '"decision": *"block"'
agent '{"requestShape":"foreground","finished":true}'
check "stop-release-agent-foreground: a foreground agent that just returned does not release the stop" "$(rlp ra3)" '"decision": *"block"'
agent '{"requestShape":"background"}' 202001010000
check "stop-release-agent-stale: a background agent silent for long does not release the stop" "$(rlp ra4)" '"decision": *"block"'
rm -f "$sa"/*
{ jq -nc '{type:"assistant",message:{content:[{type:"tool_use",name:"Bash",input:{}}]}}'; jq -nc '{type:"assistant",message:{content:[{type:"tool_use",name:"mcp__catnap__compact_now",input:{}}]}}'; jq -nc '{type:"assistant",message:{content:[{type:"text",text:"done"}]}}'; } > "$rl/tr/s1.jsonl"
check_empty "stop-release-catnap-race: a turn that ended on compact_now lets the compaction run before the flag is on disk" "$(rlp rc1)"
jq -nc '{type:"assistant",message:{content:[{type:"tool_use",name:"Bash",input:{}}]}}' >> "$rl/tr/s1.jsonl"
check "stop-release-catnap-later-call: a tool call after compact_now does not release the stop" "$(rlp rc2)" '"decision": *"block"'
{ jq -nc '{type:"assistant",message:{content:[{type:"tool_use",name:"mcp__catnap__compact_now",input:{}}]}}'; jq -nc '{type:"system",subtype:"compact_boundary"}'; jq -nc '{type:"assistant",message:{content:[{type:"text",text:"continuing"}]}}'; } > "$rl/tr/s1.jsonl"
check "stop-release-catnap-after-compaction: once the compaction ran, compact_now no longer releases the stop" "$(rlp rc3)" '"decision": *"block"'
bgout="$TMP/bg-task.output"; : > "$bgout"
tres() { jq -nc --arg ts "$1" --arg c "$2" '{type:"user",timestamp:$ts,message:{content:[{type:"tool_result",tool_use_id:"t1",content:$c}]}}'; }
tnote() { jq -nc --arg c "<task-notification>
<task-id>$1</task-id>
$2
</task-notification>" '{type:"queue-operation",content:$c}'; }
now_iso=$(jq -nr 'now|todate'); old_iso=$(jq -nr '(now-3600)|todate')
bgbase() { { jq -nc '{type:"assistant",message:{content:[{type:"tool_use",name:"Bash",input:{}}]}}'; tres "$now_iso" "$1"; jq -nc '{type:"assistant",message:{content:[{type:"text",text:"waiting"}]}}'; } > "$rl/tr/s1.jsonl"; }
sleep 120 > "$bgout" & bgpid=$!
bgbase "Command running in background with ID: bx1. Output is being written to: $bgout. You will be notified when it completes."
check_empty "stop-release-bash-live: a session waiting for its running background command may stop" "$(rlp rb1)"
bgbase "Command did not complete within its 120s timeout and was moved to the background (ID: bx2). Output is being written to: $bgout. You will be notified when it completes."
check_empty "stop-release-bash-moved: a command moved to the background on timeout counts as running" "$(rlp rb2)"
tnote bx2 '<status>completed</status>' >> "$rl/tr/s1.jsonl"
check "stop-release-bash-ended: a background command with its completion notice does not release the stop" "$(rlp rb3)" '"decision": *"block"'
kill "$bgpid" 2>/dev/null; wait "$bgpid" 2>/dev/null
bgbase "Command running in background with ID: bx3. Output is being written to: $bgout. You will be notified when it completes."
check "stop-release-bash-released: a background command nobody runs any more does not release the stop" "$(rlp rb4)" '"decision": *"block"'
bgbase "Monitor started (task mx1, expires in 30m unless the source ends first; you get one notice at expiry)."
check_empty "stop-release-monitor-live: a session waiting for its monitor may stop" "$(rlp rm1)"
tnote mx1 '<event>line 1</event>' >> "$rl/tr/s1.jsonl"
check_empty "stop-release-monitor-event: an event from a monitor does not end it" "$(rlp rm2)"
tnote mx1 '<status>completed</status>' >> "$rl/tr/s1.jsonl"
check "stop-release-monitor-ended: a monitor whose stream ended does not release the stop" "$(rlp rm3)" '"decision": *"block"'
{ jq -nc '{type:"assistant",message:{content:[{type:"tool_use",name:"Monitor",input:{}}]}}'; tres "$old_iso" "Monitor started (task mx2, expires in 30m unless the source ends first)."; } > "$rl/tr/s1.jsonl"
check "stop-release-monitor-expired: a monitor past its expiry does not release the stop" "$(rlp rm4)" '"decision": *"block"'

out=$(jq -n --arg c "$proj" '{cwd:$c,source:"compact"}' | "$H/session-start.sh")
check "session-start after compact re-injects plan" "$out" 'Context was just compacted.*2 open, 1 blocked'
check "session-start carries last log" "$out" 'T00 done: baseline green'
out=$(jq -n --arg c "$ph" '{cwd:$c,source:"compact"}' | "$H/session-start.sh" 2>&1)
check "session-start-pipe-long-header: a running plan with a 100 KiB line 3 is still re-injected" "$out" 'h\.md.*1 open'
sed -i.bak -E 's/^- \[ \] (T0[12])/- [x] \1/' "$proj/docs/plans/smoke.md"
out=$(sp "done" | HOME="$TMP" "$H/stop-guard.sh"); check_empty "0 open: stop allowed" "$out"

echo "== subagent-evidence"
tr_none="$TMP/tr-none.jsonl"; tr_grep="$TMP/tr-grep.jsonl"
jq -nc '{message:{content:[{type:"text",text:"Found it in src/app.py:12"}]}}' > "$tr_none"
{ jq -nc '{message:{content:[{type:"tool_use",name:"Grep",input:{}}]}}'; jq -nc '{message:{content:[{type:"tool_use",name:"Read",input:{}}]}}'; } > "$tr_grep"
se() { jq -n --arg a "$1" --arg t "$2" --arg l "$3" '{agent_type:$a,agent_transcript_path:$t,last_assistant_message:$l,stop_hook_active:false}'; }
out=$(se scout "$tr_none" "Found it in src/app.py:12. TOOLS USED: Grep:1" | "$H/subagent-evidence.sh")
check "scout with 0 tool calls -> block" "$out" 'EVIDENCE GUARD.*no Grep/Glob/Read'
out=$(se scout "$tr_grep" "src/app.py:12-40 handles auth. TOOLS USED: Grep:1 Read:1" | "$H/subagent-evidence.sh")
check_empty "scout with Grep+Read and a path -> allow" "$out"
out=$(se scout "$tr_grep" "It is handled somewhere in the auth module." | "$H/subagent-evidence.sh")
check "scout answer without a path -> block" "$out" 'names no file path'
out=$(se scout "$tr_none" "NOT FOUND: no matches for foo" | "$H/subagent-evidence.sh")
check "NOT FOUND with 0 tool calls -> block" "$out" 'search that never happened'
out=$(se test-runner "$tr_grep" "PASS 12 tests" | "$H/subagent-evidence.sh")
check "test-runner without Bash -> block" "$out" 'no Bash call'
jq -nc '{message:{content:[{type:"tool_use",name:"Bash",input:{}}]}}' > "$TMP/tr-bash.jsonl"
out=$(se test-runner "$TMP/tr-bash.jsonl" $'COMMAND: pytest -q\nPASS: 12 passed. TOOLS USED: Bash:1' | "$H/subagent-evidence.sh")
check_empty "test-runner with Bash+COMMAND+PASS -> allow" "$out"
out=$(se test-runner "$TMP/tr-bash.jsonl" "12 passed" | "$H/subagent-evidence.sh")
check "test-runner without COMMAND: line -> block" "$out" 'must contain the exact COMMAND'
out=$(se worker "$tr_none" "T05 done: added parser. TOOLS USED: none" | "$H/subagent-evidence.sh")
check "worker with no Edit/Write/Bash -> block" "$out" 'did no work'
out=$(se researcher "$tr_none" "NOT DONE: no network" | "$H/subagent-evidence.sh")
check_empty "NOT DONE always allowed" "$out"
out=$(se scout "$tr_none" "anything" | jq '.stop_hook_active=true' | "$H/subagent-evidence.sh")
check_empty "stop_hook_active -> allow (no loop)" "$out"
sebig() { { printf '%s\n' "$3"; cat "$filler"; } > "$TMP/se-big.txt"; jq -n --arg a "$1" --arg t "$2" --rawfile l "$TMP/se-big.txt" '{agent_type:$a,agent_transcript_path:$t,last_assistant_message:$l,stop_hook_active:false}' | "$H/subagent-evidence.sh" 2>&1; }
check_empty "subagent-evidence-pipe-scout: a path on line 1 of a 100 KiB report passes" "$(sebig scout "$tr_grep" "src/app.py:12 handles auth.")"
check_empty "subagent-evidence-pipe-test-runner: COMMAND and PASS on line 1 of a 100 KiB report pass" "$(sebig test-runner "$TMP/tr-bash.jsonl" "COMMAND: pytest -q PASS 1")"
check_empty "subagent-evidence-pipe-not-done: NOT DONE on line 1 of a 100 KiB report passes" "$(sebig worker "$tr_none" "NOT DONE: x")"

tr_graph="$TMP/tr-graph.jsonl"
{ jq -nc '{message:{content:[{type:"tool_use",name:"mcp__graphify__get_node",input:{}}]}}'; jq -nc '{message:{content:[{type:"tool_use",name:"mcp__graphify__get_neighbors",input:{}}]}}'; } > "$tr_graph"
out=$(se scout "$tr_graph" "FILES: src/app.py:L93 assemble(). TOOLS USED: mcp__graphify__get_node:1" | "$H/subagent-evidence.sh")
check_empty "scout answering from a code graph -> allow" "$out"
out=$(se scout "$tr_graph" "it lives somewhere in the auth module" | "$H/subagent-evidence.sh")
check "code-graph answer without a path -> block" "$out" 'names no file path'

tr_web="$TMP/tr-web.jsonl"
jq -nc '{message:{content:[{type:"tool_use",name:"WebSearch",input:{}}]}}' > "$tr_web"
out=$(se web-researcher "$tr_grep" "The rate grew 12% in 2026." | "$H/subagent-evidence.sh")
check "an unknown web agent without a web call -> block" "$out" 'no WebFetch/WebSearch call'
out=$(se web-researcher "$tr_web" "The rate grew 12%." | "$H/subagent-evidence.sh")
check "an unknown web agent without a URL -> block" "$out" 'carries the URL it came from'
out=$(se web-researcher "$tr_web" "Grew 12% (https://example.org/report, 2026-04-01)." | "$H/subagent-evidence.sh")
check_empty "an unknown web agent with a URL -> allow" "$out"
out=$(se file-reader "$tr_web" "The file defines fee()." | "$H/subagent-evidence.sh")
check "an unknown file agent without a read -> block" "$out" 'no Read/Grep/Glob call'
out=$(se file-reader "$tr_grep" "It lives somewhere in the billing module." | "$H/subagent-evidence.sh")
check "an unknown file agent without a path -> block" "$out" 'names the path it came from'
out=$(se file-reader "$tr_grep" "src/billing/fee.py:41 def fee(). TOOLS USED: Read:1" | "$H/subagent-evidence.sh")
check_empty "an unknown file agent with a path -> allow" "$out"

echo "== guard-subagent / guard-model-switch"
gs() { jq -n '{session_id:"g1",tool_input:{subagent_type:"scout"}}'; }
out=$(gs | CC_SUBAGENT_BUDGET=2 "$H/guard-subagent.sh"); check "1/2 allow" "$out" '"permissionDecision": *"allow"'
out=$(gs | CC_SUBAGENT_BUDGET=2 "$H/guard-subagent.sh"); check "2/2 allow" "$out" '"permissionDecision": *"allow"'
out=$(gs | CC_SUBAGENT_BUDGET=2 "$H/guard-subagent.sh"); check "3/2 deny" "$out" '"permissionDecision": *"deny"'
gm="$TMP/gm"; mkdir -p "$gm/.claude/agents"
printf -- '---\nname: scout\nmodel: haiku\n---\n' > "$gm/.claude/agents/scout.md"
printf -- '---\nname: reviewer\nmodel: opus\n---\n' > "$gm/.claude/agents/reviewer.md"
printf -- '---\nname: verifier\nmodel: claude-sonnet-5-5\n---\n' > "$gm/.claude/agents/verifier.md"
gmc() { jq -n --arg c "$gm" --arg t "$1" --arg m "$2" '{session_id:("gm-"+$t+$m),cwd:$c,tool_input:{subagent_type:$t,model:$m,prompt:"p",description:"d"}}' \
  | HOME="$TMP" CLAUDE_CODE_SUBAGENT_MODEL=sonnet "$H/guard-subagent.sh"; }
out=$(gmc scout opus)
check "subagent-model-up: opus asked for a haiku agent is dropped" "$out" '"updatedInput"'
if printf '%s' "$out" | jq -e '.hookSpecificOutput.updatedInput | (has("model") | not) and .prompt == "p" and .subagent_type == "scout"' >/dev/null 2>&1; then ok "subagent-model-up: the rest of the input is kept"; else bad "subagent-model-up: the rest of the input is kept" "$out"; fi
out=$(gmc verifier claude-fable-5-1); check "subagent-model-up: a full fable id over a sonnet agent is dropped" "$out" '"updatedInput"'
out=$(gmc general-purpose opus); check "subagent-model-up: no definition, capped by CLAUDE_CODE_SUBAGENT_MODEL" "$out" '"updatedInput"'
out=$(gmc reviewer haiku); if grep -q updatedInput < <(printf '%s' "$out"); then bad "subagent-model-down: a cheaper model is left alone" "$out"; else ok "subagent-model-down: a cheaper model is left alone"; fi
out=$(gmc reviewer opus); if grep -q updatedInput < <(printf '%s' "$out"); then bad "subagent-model-same: the agent's own model is left alone" "$out"; else ok "subagent-model-same: the agent's own model is left alone"; fi
printf -- '---\nname: test-runner\nmodel: sonnet\neffort: low\n---\n' > "$gm/.claude/agents/test-runner.md"
gec() { jq -n --arg c "$gm" --arg t "$1" --arg e "$2" --arg m "${3:-}" '{session_id:("ge-"+$t+$e+$m),cwd:$c,tool_input:({subagent_type:$t,effort:$e,prompt:"p",description:"d"} + (if $m == "" then {} else {model:$m} end))}' \
  | HOME="$TMP" CLAUDE_CODE_SUBAGENT_MODEL=sonnet CLAUDE_CODE_SUBAGENT_EFFORT="${GE_ENV-medium}" "$H/guard-subagent.sh"; }
noeffort() { printf '%s' "$1" | jq -e '.hookSpecificOutput.updatedInput | (has("effort") | not) and .prompt == "p"' >/dev/null 2>&1; }
out=$(gec test-runner max); if noeffort "$out"; then ok "subagent-effort-over: max asked for a low agent is dropped"; else bad "subagent-effort-over: max asked for a low agent is dropped" "$out"; fi
out=$(gec test-runner low); if grep -q updatedInput < <(printf '%s' "$out"); then bad "subagent-effort-within: the agent's own effort is left alone" "$out"; else ok "subagent-effort-within: the agent's own effort is left alone"; fi
out=$(gec general-purpose high); if noeffort "$out"; then ok "subagent-effort-env-cap: no definition, capped by CLAUDE_CODE_SUBAGENT_EFFORT"; else bad "subagent-effort-env-cap: no definition, capped by CLAUDE_CODE_SUBAGENT_EFFORT" "$out"; fi
out=$(gec scout xhigh); if noeffort "$out"; then ok "subagent-effort-env-cap: a definition without effort falls back to the env cap"; else bad "subagent-effort-env-cap: a definition without effort falls back to the env cap" "$out"; fi
out=$(GE_ENV='' gec general-purpose max); if grep -q updatedInput < <(printf '%s' "$out"); then bad "subagent-effort-nocap: no definition and no env leaves effort alone" "$out"; else ok "subagent-effort-nocap: no definition and no env leaves effort alone"; fi
out=$(gec fork max); if grep -q updatedInput < <(printf '%s' "$out"); then bad "subagent-effort-fork: a fork is left alone" "$out"; else ok "subagent-effort-fork: a fork is left alone"; fi
out=$(gec test-runner high opus); if printf '%s' "$out" | jq -e '.hookSpecificOutput.updatedInput | (has("effort") | not) and (has("model") | not) and .prompt == "p"' >/dev/null 2>&1; then ok "subagent-effort-and-model: both dropped in one updatedInput"; else bad "subagent-effort-and-model: both dropped in one updatedInput" "$out"; fi
out=$(jq -n '{context_tokens:50000,from_model:"sonnet",to_model:"opus",source:"user"}' | "$H/guard-model-switch.sh")
check "switch at 50k ctx -> ask" "$out" '"permissionDecision": *"ask"'
out=$(jq -n '{context_tokens:1000,from_model:"sonnet",to_model:"opus",source:"user"}' | "$H/guard-model-switch.sh")
check "switch at 1k ctx -> allow" "$out" '"permissionDecision": *"allow"'

echo "== turn-guard"
tg="$TMP/tg"; mkdir -p "$tg/.claude/agents" "$tg/t/subagents"
printf -- '---\nname: lim\nmodel: haiku\nmaxTurns: 10\n---\n' > "$tg/.claude/agents/lim.md"
printf -- '---\nname: nolim\nmodel: haiku\n---\n' > "$tg/.claude/agents/nolim.md"
tgt() {
  local a=$1 n=$2 per=${3:-1} i j
  for ((i = 1; i <= n; i++)); do
    for ((j = 1; j <= per; j++)); do jq -nc --arg m "msg_$i" --arg u "toolu_${i}_$j" '{type:"assistant",message:{id:$m,content:[{type:"tool_use",id:$u,name:"Bash",input:{}}]}}'; done
    for ((j = 1; j <= per; j++)); do jq -nc --arg u "toolu_${i}_$j" '{type:"user",message:{content:[{type:"tool_result",tool_use_id:$u}]}}'; done
  done > "$tg/t/subagents/agent-$a.jsonl"
}
tgp() {
  jq -n --arg e "$1" --arg a "$2" --arg at "$3" --arg tool "$4" --arg u "$5" --arg c "$tg" --arg tp "$tg/t.jsonl" \
    '{hook_event_name:$e,session_id:"tg1",cwd:$c,transcript_path:$tp} + (if $tool == "" then {} else {tool_name:$tool,tool_use_id:$u,tool_input:{}} end) + (if $a == "" then {} else {agent_id:$a,agent_type:$at} end)' \
    | HOME="$TMP" "$H/turn-guard.sh" 2>&1
}
tgdeny='"permissionDecision": *"deny"'
tgt a9 9; tgt a10 10; tgt a1 1; tgt a30 30
if [ -x "$H/turn-guard.sh" ]; then ok "turn-guard-present: the hook is installed and executable"; else bad "turn-guard-present: the hook is installed and executable" "missing or not +x"; fi
out_main=$(tgp PreToolUse "" "" Bash toolu_9_1); check_empty "turn-guard-main-silent: no agent_id, no output" "$out_main"
out=$(tgp PreToolUse a30 ghost Bash toolu_30_1); check_empty "turn-guard-no-limit: an agent without a definition is left alone" "$out"
out=$(tgp PreToolUse a30 nolim Bash toolu_30_1); check_empty "turn-guard-no-limit: a definition without maxTurns is left alone" "$out"
out_early=$(tgp PreToolUse a1 lim Bash toolu_1_1); check_empty "turn-guard-early: turn 1 of 10, no output" "$out_early"
out_deny=$(tgp PreToolUse a9 lim Bash toolu_9_1); check "turn-guard-deny: turn maxTurns-1 is refused" "$out_deny" "$tgdeny"
check "turn-guard-deny: the reason says TURN LIMIT" "$out_deny" 'TURN LIMIT'
out=$(tgp PreToolUse a10 lim Bash toolu_10_1); check "turn-guard-deny-last: turn maxTurns is refused" "$out" "$tgdeny"
tgt a8 8; out=$(tgp PreToolUse a8 lim Bash toolu_8_1); check_empty "turn-guard-deny: turn maxTurns-2 still works" "$out"
jq -nc '{type:"assistant",message:{id:"msg_9",content:[{type:"tool_use",id:"toolu_9_1",name:"Bash",input:{}}]}}' >> "$tg/t/subagents/agent-a8.jsonl"
out=$(tgp PreToolUse a8 lim Bash toolu_9_1); check "turn-guard-tail: a turn appended after the last read is counted" "$out" "$tgdeny"
out_hb=$(tgp PreToolUse a9 lim SubagentHandback toolu_9_1); check_empty "turn-guard-handback: SubagentHandback passes without a decision" "$out_hb"
if grep -qE "$tgdeny" < <(printf '%s' "$out_deny") && ! grep -q '"allow"' < <(printf '%s%s%s%s' "$out_main" "$out_early" "$out_deny" "$out_hb") && ! grep -q 'allow' "$H/turn-guard.sh" 2>/dev/null; then ok "turn-guard-never-allow: a refusal or nothing"; else bad "turn-guard-never-allow: a refusal or nothing" "$out_deny$out_hb"; fi
out=$(CC_DISABLED_HOOKS=x,turn-guard tgp PreToolUse a9 lim Bash toolu_9_1)
if grep -qE "$tgdeny" < <(printf '%s' "$out_deny") && [ -z "$out" ]; then ok "turn-guard-disabled: CC_DISABLED_HOOKS=turn-guard silences it"; else bad "turn-guard-disabled: CC_DISABLED_HOOKS=turn-guard silences it" "$out"; fi
tgt p8 8 3; out=$(tgp PreToolUse p8 lim Bash toolu_8_3); check_empty "turn-guard-parallel: three calls of one response are one turn (8 of 10)" "$out"
tgt p9 9 3; out=$(tgp PreToolUse p9 lim Bash toolu_9_2); check "turn-guard-parallel: the ninth response is refused whichever call asks" "$out" "$tgdeny"
tgt l7 7; out=$(tgp PreToolUse l7 lim Bash toolu_8_1); check_empty "turn-guard-lag: a call not yet in the transcript is the next turn (8 of 10)" "$out"
tgt l8 8; out=$(tgp PreToolUse l8 lim Bash toolu_9_1); check "turn-guard-lag: a call not yet in the transcript is the next turn (9 of 10)" "$out" "$tgdeny"
tgt r 12; tgp SubagentStart r lim "" "" >/dev/null
tgt r 13; out=$(tgp PreToolUse r lim Bash toolu_13_1); check_empty "turn-guard-resume: turn 1 of the new leg, no output" "$out"
tgt r 20; out=$(tgp PreToolUse r lim Bash toolu_20_1); check_empty "turn-guard-resume: turn 8 of the new leg, no output" "$out"
tgt r 21; out=$(tgp PreToolUse r lim Bash toolu_21_1); check "turn-guard-resume: turn maxTurns-1 of the new leg is refused" "$out" "$tgdeny"
tgs="$XDG_STATE_HOME/cc-turn-guard"; mkdir -p "$tgs/old" "$tgs/tg1"; : > "$tgs/old/x.seen"; : > "$tgs/tg1/fresh.seen"
python3 -c 'import os, sys, time; t = time.time() - 4 * 86400; os.utime(sys.argv[1], (t, t))' "$tgs/old/x.seen"
tgt g 0; tgp SubagentStart g lim "" "" >/dev/null
if [ ! -e "$tgs/old/x.seen" ] && [ -e "$tgs/tg1/fresh.seen" ]; then ok "turn-guard-state-gc: state older than two days is removed, fresh state stays"; else bad "turn-guard-state-gc: state older than two days is removed, fresh state stays" "$(ls -R "$tgs" 2>&1 | head -c 200)"; fi
if [ -f "$TARGET/settings.json" ]; then
  tgw=$(jq -r 'def has_tg: any(.hooks[]?; (.command // "") | test("turn-guard\\.sh$")); [((.hooks.SubagentStart // []) | any(.[]; has_tg)), ((.hooks.PreToolUse // []) | any(.[]; (.matcher // "") == "" and has_tg)), ((.hooks.PostToolUse // []) | any(.[]; (.matcher // "") == "" and has_tg)), ([.hooks[]?[]?.hooks[]? | select((.command // "") | test("turn-guard\\.sh$")) | select(has("onFailure"))] | length == 0)] | map(tostring) | join(" ")' "$TARGET/settings.json" 2>/dev/null)
  if [ "$tgw" = "true true true true" ]; then ok "turn-guard-wired: SubagentStart, PreToolUse and PostToolUse for every tool, no onFailure"; else bad "turn-guard-wired: SubagentStart, PreToolUse and PostToolUse for every tool, no onFailure" "start pre post no-onFailure: $tgw"; fi
fi
printf -- '---\nname: oct\nmaxTurns: 010\n---\n' > "$tg/.claude/agents/oct.md"
printf -- '---\nname: nine\nmaxTurns: 09\n---\n' > "$tg/.claude/agents/nine.md"
tgt z7 7; out=$(tgp PreToolUse z7 oct Bash toolu_7_1); tgt z9 9; out2=$(tgp PreToolUse z9 oct Bash toolu_9_1)
if [ -z "$out" ] && grep -qE "$tgdeny" < <(printf '%s' "$out2"); then ok "turn-guard-leading-zero: maxTurns 010 is ten turns, not eight"; else bad "turn-guard-leading-zero: maxTurns 010 is ten turns, not eight" "turn 7: $out turn 9: $out2"; fi
tgt y8 8; out=$(tgp PreToolUse y8 nine Bash toolu_8_1); check "turn-guard-leading-zero: maxTurns 09 is nine turns" "$out" "$tgdeny"
tgctx() { [ "$(printf '%s' "$1" | jq -r --arg e "$2" --arg n "$3" '.hookSpecificOutput | .hookEventName == $e and (.additionalContext | test("TURN LIMIT") and test("(^|[^0-9])" + $n + "([^0-9]|$)"))' 2>/dev/null)" = true ]; }
tgt n7 7; out=$(tgp PostToolUse n7 lim Bash toolu_7_1); check_empty "turn-guard-notice: turn maxTurns-3, no output" "$out"
tgt n8 8 2; out=$(tgp PostToolUse n8 lim Bash toolu_8_1)
if tgctx "$out" PostToolUse 2; then ok "turn-guard-notice: turn maxTurns-2 names the turns left"; else bad "turn-guard-notice: turn maxTurns-2 names the turns left" "$out"; fi
out2=$(tgp PostToolUse n8 lim Bash toolu_8_2)
if tgctx "$out" PostToolUse 2 && [ -z "$out2" ]; then ok "turn-guard-notice-once: a second call of the same turn, no output"; else bad "turn-guard-notice-once: a second call of the same turn, no output" "$out2"; fi
out=$(tgp SubagentStart s1 lim "" "")
if tgctx "$out" SubagentStart 10; then ok "turn-guard-announce: the agent is told its limit and where TURN LIMIT comes from"; else bad "turn-guard-announce: the agent is told its limit and where TURN LIMIT comes from" "$out"; fi
out2=$(tgp SubagentStart s2 nolim "" "")
if tgctx "$out" SubagentStart 10 && [ -z "$out2" ]; then ok "turn-guard-announce: nothing for an agent without a limit"; else bad "turn-guard-announce: nothing for an agent without a limit" "$out2"; fi
printf -- '---\nname: worker\nmodel: sonnet\nmaxTurns: 10\n---\n' > "$tg/.claude/agents/worker.md"
sef() { jq -n --arg a "$1" --arg t "$tg/t/subagents/agent-$1.jsonl" '{session_id:"tg1",agent_id:$a,agent_type:"worker",agent_transcript_path:$t,last_assistant_message:"Half of the parser is written. NOT CHECKED: the tests.",stop_hook_active:false}' | "$H/subagent-evidence.sh"; }
tgt f0 9; tgt f9 9
out0=$(sef f0); tgp PreToolUse f9 worker Bash toolu_9_1 >/dev/null; out=$(sef f9)
if grep -qE '"decision": *"block"' < <(printf '%s' "$out0") && [ -z "$out" ]; then ok "subagent-evidence-forced: a report forced by turn-guard passes, the same report without the marker is blocked"; else bad "subagent-evidence-forced: a report forced by turn-guard passes, the same report without the marker is blocked" "unmarked: $out0 marked: $out"; fi
tgp SubagentStart f9 worker "" "" >/dev/null; out=$(sef f9); check "subagent-evidence-forced: a new leg clears the marker" "$out" '"decision": *"block"'
out=$(jq -n --arg c "$gm" '{session_id:"ad1",cwd:$c,tool_input:{subagent_type:"scout",model:"opus",prompt:"p",description:"d"}}' | HOME="$TMP" CLAUDE_CODE_SUBAGENT_MODEL=sonnet "$H/guard-subagent.sh")
if [ -x "$H/agent-def.sh" ] && ! grep -q 'frontmatter()' "$H/guard-subagent.sh" && grep -q updatedInput < <(printf '%s' "$out"); then ok "agent-def-shared: guard-subagent and turn-guard read definitions through one lookup"; else bad "agent-def-shared: guard-subagent and turn-guard read definitions through one lookup" "$out"; fi

echo "== advisor-check"
printf '[DEBUG] [AdvisorTool] Server-side tool enabled with claude-opus-5 as the advisor model\n' > "$TMP/adv-ok.log"
printf '[DEBUG] [AdvisorTool] Skipping advisor - sonnet cannot advise opus (advisor must be at least as capable as the base model)\n' > "$TMP/adv-skip.log"
printf '[DEBUG] GrowthBook is off for this session: telemetry opted out\n[DEBUG] [engine] turn 1 start\n' > "$TMP/adv-gate.log"
out=$(CLAUDE_CONFIG_DIR=/nonexistent bash "$SRC/advisor-check.sh" --log "$TMP/adv-ok.log" 2>&1); rc=$?
check "advisor-check reads an enabled log" "$out" 'ENABLED . claude-opus-5'
[ "$rc" -eq 0 ] && ok "advisor-check exits 0 when enabled" || bad "advisor-check exits 0 when enabled" "exit $rc"
out=$(CLAUDE_CONFIG_DIR=/nonexistent bash "$SRC/advisor-check.sh" --log "$TMP/adv-skip.log" 2>&1); rc=$?
check "advisor-check relays the skip reason" "$out" 'cannot advise opus'
[ "$rc" -ne 0 ] && ok "advisor-check exits non-zero when disabled" || bad "advisor-check exits non-zero when disabled" "exit $rc"
out=$(CLAUDE_CONFIG_DIR=/nonexistent bash "$SRC/advisor-check.sh" --log "$TMP/adv-gate.log" 2>&1)
check "advisor-check names telemetry when the gate closed silently" "$out" 'GrowthBook is off'

echo "== coverage gate"
cg="$SRC/project-template/scripts/coverage_gate.py"
cgdir="$TMP/cov"; mkdir -p "$cgdir"
echo '{"totals":{"percent_covered":73.4}}' > "$cgdir/coverage.json"
printf '{"format":"coverage-py","report":"coverage.json","floor":70.0,"tolerance":0.2}\n' > "$cgdir/.coverage-gate.json"
out=$(python3 "$cg" --root "$cgdir" 2>&1)
check "coverage grew: floor raised" "$out" 'floor raised from 70.00'
out=$(python3 "$cg" --root "$cgdir" 2>&1)
check "coverage unchanged: pass" "$out" 'PASS 73.40% \(floor 73.40%\)'
echo '{"totals":{"percent_covered":71.9}}' > "$cgdir/coverage.json"
out=$(python3 "$cg" --root "$cgdir" 2>&1); rc=$?
check "coverage fell: fail" "$out" 'FAIL 71.90% < floor 73.40%'
[ "$rc" -ne 0 ] && ok "coverage gate exits non-zero on a drop" || bad "coverage gate exits non-zero on a drop" "exit $rc"
floor_before=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["floor"])' "$cgdir/.coverage-gate.json")
[ "$floor_before" = "73.4" ] && ok "a drop does not lower the floor" || bad "a drop does not lower the floor" "floor is $floor_before"
printf 'SF:a.js\nLF:10\nLH:8\nend_of_record\n' > "$cgdir/lcov.info"
printf '{"format":"lcov","report":"lcov.info","floor":0,"tolerance":0.2}\n' > "$cgdir/.coverage-gate.json"
out=$(python3 "$cg" --root "$cgdir" 2>&1)
check "lcov report is understood" "$out" 'PASS 80.00%'
rm -f "$cgdir/.coverage-gate.json"
out=$(python3 "$cg" --root "$cgdir" 2>&1)
check "missing config explains itself" "$out" 'no .coverage-gate.json'

echo "== advisor-stats"
adir="$TMP/projects"; mkdir -p "$adir"
python3 - "$adir/s1.jsonl" <<'PYEOF'
import json, sys
rows = [{"type":"assistant","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":100000,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"x"}]}},
        {"type":"assistant","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":300000,"cache_creation_input_tokens":0},"content":[{"type":"server_tool_use","name":"advisor","input":{}}]}}]
open(sys.argv[1], "w").write("\n".join(json.dumps(r) for r in rows))
PYEOF
out=$(bash "$SRC/advisor-stats.sh" "$adir" 2>&1)
check "advisor-stats counts a call" "$out" 'advisor calls: 1'
check "advisor-stats reports forwarded context" "$out" 'max 300k per call'
rm -f "$adir/s1.jsonl"
out=$(bash "$SRC/advisor-stats.sh" "$adir" 2>&1)
check "advisor-stats on an empty directory" "$out" 'no transcripts with model turns found'

echo "== statusline"
out=$(jq -n '{model:{display_name:"Sonnet 5"},effort:{level:"medium"},context_window:{used_percentage:42.7},rate_limits:{five_hour:{used_percentage:61,resets_at:(now+5400)},seven_day:{used_percentage:23}},prompt_cache:{warm:false,ttl:"1h",hit_ratio:0.83,last_miss_cause:{causes:["model_changed"]},recache_tokens_if_cold:123456},workspace:{current_dir:"/x/myproj"}}' | "$TARGET/statusline.sh" | sed -E 's/\x1B\[[0-9;]*m//g')
check "statusline renders dir/model/ctx/5h/7d" "$out" 'myproj  Sonnet 5/medium  ctx 42%  5h 61%/(89|90)m  7d 23%'
check "statusline shows cold cache cause and recache size" "$out" 'cache cold:model_changed 123k  hit 83%'

echo "== graph-setup"
G="$TARGET/graph-setup.sh"
if [ -x "$G" ]; then ok "graph-setup.sh present and executable"; else bad "graph-setup.sh present and executable" "missing or not +x"; fi
gdir="$TMP/graph"; mkdir -p "$gdir"
python3 - "$gdir" <<'PYG'
import json, pathlib, sys
d = pathlib.Path(sys.argv[1])
def w(name, nodes, links, files=1):
    json.dump({"nodes": [{"id": str(i), "source_file": "f%d.py" % (i % files)} for i in range(nodes)],
               "links": links}, open(d / name, "w"))
w("fit.json", 40, [{"confidence": "EXTRACTED"}] * 50, files=4)
w("thin.json", 5, [{"confidence": "EXTRACTED"}] * 4)
w("guessy.json", 40, [{"confidence": "INFERRED"}] * 30 + [{"confidence": "EXTRACTED"}] * 20, files=4)
w("narrow.json", 40, [{"confidence": "EXTRACTED"}] * 50, files=2)
(d / "broken.json").write_text("not json")
PYG
out=$(bash "$G" --stats "$gdir/fit.json" 4 2>&1); rc=$?
check "graph-setup: a usable graph is FIT" "$out" 'FIT'
[ "$rc" -eq 0 ] && ok "graph-setup: FIT exits 0" || bad "graph-setup: FIT exits 0" "exit $rc"
out=$(bash "$G" --stats "$gdir/thin.json" 2>&1); rc=$?
check "graph-setup: too few nodes is UNFIT" "$out" 'only 5 nodes'
[ "$rc" -eq 2 ] && ok "graph-setup: UNFIT exits 2" || bad "graph-setup: UNFIT exits 2" "exit $rc"
out=$(bash "$G" --stats "$gdir/guessy.json" 4 2>&1)
check "graph-setup: too many INFERRED edges is UNFIT" "$out" '60\.0% of edges are INFERRED'
out=$(bash "$G" --stats "$gdir/narrow.json" 20 2>&1)
check "graph-setup: poor file coverage is UNFIT" "$out" 'covers 10% of code files'
out=$(bash "$G" --stats "$gdir/broken.json" 2>&1); rc=$?
check "graph-setup: an unreadable graph is reported, not crashed" "$out" 'unreadable graph'
[ "$rc" -eq 2 ] && ok "graph-setup: unreadable exits 2" || bad "graph-setup: unreadable exits 2" "exit $rc"
out=$(bash "$G" --stats 2>&1); rc=$?
[ "$rc" -eq 64 ] && ok "graph-setup: --stats without a path exits 64" || bad "graph-setup: --stats without a path exits 64" "exit $rc"
mkdir -p "$gdir/umbrella" && touch "$gdir/umbrella/.gitmodules"
( cd "$gdir/umbrella" && git init -q 2>/dev/null )
out=$(cd "$gdir/umbrella" && bash "$G" 2>&1); rc=$?
check "graph-setup: an umbrella repository is refused" "$out" 'has submodules'
[ "$rc" -eq 2 ] && ok "graph-setup: umbrella refusal exits 2" || bad "graph-setup: umbrella refusal exits 2" "exit $rc"
out=$(cd "$TMP" && bash "$G" 2>&1)
check "graph-setup: a non-repository is refused" "$out" 'not a git repository|is not on PATH'
if grep -q 'mcp__graphify__get_node' "$TARGET/agents/scout.md"; then ok "scout may call the graph tools"; else bad "scout may call the graph tools" "not in tools:"; fi
if [ -f "$TARGET/skills/graphify/SKILL.md" ]; then ok "graphify skill installed"; else bad "graphify skill installed" "missing"; fi
if grep -qx 'name: verify-task' "$TARGET/skills/verify-task/SKILL.md" 2>/dev/null; then ok "skill-verify-task-installed: the independent check is /verify-task"; else bad "skill-verify-task-installed: the independent check is /verify-task" "missing $TARGET/skills/verify-task/SKILL.md"; fi
if [ -f "$TARGET/skills/verify/SKILL.md" ] && grep -q 'verify:passed|failed' "$TARGET/skills/verify/SKILL.md"; then bad "no-stale-verify: the harness no longer holds the name of the built-in verify" "$TARGET/skills/verify"; else ok "no-stale-verify: the harness no longer holds the name of the built-in verify"; fi

echo "== night.sh"
N="$SRC/night.sh"
nd="$TMP/night"; mkdir -p "$nd/docs/plans" "$nd/tasks/10-x/03-y" "$nd/.claude"
printf '# Analysis\n\n- [ ] look at this\n' > "$nd/docs/plans/notaplan.md"
printf -- '---\nstatus: paused\ncreated: 2026-09-17\n---\n# P\n## Tasks\n- [!] T01 x\n' > "$nd/tasks/10-x/03-y/PLAN.md"
printf -- '---\nstatus: running\ncreated: 2026-09-17\n---\n# P\n## Tasks\n- [x] T01 x\n' > "$nd/docs/plans/finished.md"
printf -- '---\nstatus: running\ncreated: 2026-09-17\n---\n# P\n## Notes\n- [ ] a bullet\n' > "$nd/docs/plans/notasks.md"
out=$(bash "$N" docs/plans/notaplan.md "$nd" 2>&1); rc=$?
check "night.sh: a document without front matter is not a plan" "$out" 'has no front matter'
[ "$rc" -eq 1 ] && ok "night.sh: refusal exits 1" || bad "night.sh: refusal exits 1" "exit $rc"
out=$(bash "$N" tasks/10-x/03-y "$nd" 2>&1)
check "night.sh: a task directory resolves to its PLAN.md" "$out" 'plan is paused'
check "night.sh: paused says why and what to do" "$out" 'NEED_HUMAN'
out=$(bash "$N" docs/plans/finished.md "$nd" 2>&1)
check "night.sh: a finished plan is refused" "$out" 'nothing open'
out=$(bash "$N" docs/plans/notasks.md "$nd" 2>&1)
check "night.sh: bullets without a T-number are not tasks" "$out" 'no tasks in'
out=$(bash "$N" docs/plans/missing.md "$nd" 2>&1)
check "night.sh: a missing plan is named" "$out" 'no such plan'
out=$(bash "$N" tasks/10-x "$nd" 2>&1)
check "night.sh: a directory without PLAN.md says so" "$out" 'no PLAN.md in that task directory'
fb="$TMP/fakebin"; mkdir -p "$fb"; printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/claude-calls.log"\nexit 0\n' "$TMP" > "$fb/claude"; chmod +x "$fb/claude"
nr="$TMP/nightrun"; mkdir -p "$nr/docs/plans"
printf -- '---\nstatus: draft\ncreated: 2026-10-05\n---\n# P\n## Tasks\n- [ ] T01 x — verify: `true`\n## Log\n' > "$nr/docs/plans/p.md"
printf '## 6. Gate checks\n\n### Fast tier\n\n```\ntrue\n```\n\n### Full tier\n\n```\ntrue\n```\n\n## 7. Delivery\n' > "$nr/docs/PROJECT.md"
printf 'import psycopg\n' > "$nr/db.py"
printf 'import numpy as np\n' > "$nr/calc.py"
out=$(PATH="$fb:$PATH" bash "$N" docs/plans/p.md "$nr" 2>&1)
check "night-runs-pgsql: a repository that talks to PostgreSQL gets /pgsql-slow-queries project" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/pgsql-slow-queries project'
check "night-runs-bulk: a repository with data code gets /bulk-data-check project" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/bulk-data-check project'
check "night-runs-test-audit: no audit yet, so /test-audit runs" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/test-audit'
na="$TMP/night-audit"; mkdir -p "$na/docs/plans"
printf -- '---\nstatus: draft\ncreated: 2026-10-06\n---\n# P\n## Tasks\n- [ ] T01 x — verify: `true`\n## Log\n' > "$na/docs/plans/p.md"
printf '## 6. Gate checks\n\n### Full tier\n\n```\ntrue\n```\n\n## 7. Delivery\n' > "$na/docs/PROJECT.md"
mkdir -p "$na/.venv/lib/site-packages"; printf 'import numpy\n' > "$na/.venv/lib/site-packages/vendored.py"
printf 'Auditor: x\n' > "$na/docs/plans/TEST-AUDIT.md"; cp "$TMP/claude-calls.log" "$TMP/claude-calls.saved" 2>/dev/null; : > "$TMP/claude-calls.log"
PATH="$fb:$PATH" CC_NIGHT_ATTACK=0 bash "$N" docs/plans/p.md "$na" >/dev/null 2>&1
grep -q '/test-audit' "$TMP/claude-calls.log" && bad "night-skips-fresh-test-audit: a fresh audit and a quiet run skip it" "$(cat "$TMP/claude-calls.log")" || ok "night-skips-fresh-test-audit: a fresh audit and a quiet run skip it"
grep -q '/bulk-data-check' "$TMP/claude-calls.log" && bad "night-skips-bulk: data imports only under .venv do not trigger /bulk-data-check" "$(cat "$TMP/claude-calls.log")" || ok "night-skips-bulk: data imports only under .venv do not trigger /bulk-data-check"
printf '## 6. Gate checks\n\n### Full tier\n\n```\nsleep 2\n```\n\n| Question | Answer |\n|---|---|\n| Full tier budget, minutes, whole run | 0.01 |\n\n## 7. Delivery\n' > "$na/docs/PROJECT.md"; : > "$TMP/claude-calls.log"
sed -i.bak 's/^- \[x\] T01/- [ ] T01/' "$na/docs/plans/p.md"
PATH="$fb:$PATH" CC_NIGHT_ATTACK=0 bash "$N" docs/plans/p.md "$na" >/dev/null 2>&1
check "night-runs-test-audit: a full run over budget triggers it even with a fresh audit" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/test-audit'
nb="$TMP/night-bulk-off"; mkdir -p "$nb/docs/plans"
printf -- '---\nstatus: draft\ncreated: 2026-11-30\n---\n# P\n## Tasks\n- [ ] T01 x — verify: `true`\n## Log\n' > "$nb/docs/plans/p.md"
printf '## 6. Gate checks\n\n### Full tier\n\n```\ntrue\n```\n\n## 7. Delivery\n' > "$nb/docs/PROJECT.md"; printf 'import pandas as pd\n' > "$nb/calc.py"; : > "$TMP/claude-calls.log"
PATH="$fb:$PATH" CC_NIGHT_ATTACK=0 CC_NIGHT_BULK=0 bash "$N" docs/plans/p.md "$nb" >/dev/null 2>&1
if grep -q -- '/run ' "$TMP/claude-calls.log" && ! grep -q '/bulk-data-check' "$TMP/claude-calls.log"; then ok "night-bulk-off: CC_NIGHT_BULK=0 turns the check off"; else bad "night-bulk-off: CC_NIGHT_BULK=0 turns the check off" "$(cat "$TMP/claude-calls.log")"; fi
nc="$TMP/night-cleanup"; mkdir -p "$nc/docs/plans" "$nc/.claude/scratch/p"; git -C "$nc" init -q
printf -- '---\nstatus: draft\ncreated: 2026-12-12\n---\n# P\n## Tasks\n- [ ] T01 x — verify: `true`\n## Log\n' > "$nc/docs/plans/p.md"; head -c 3000000 /dev/zero > "$nc/.claude/scratch/p/left.bin"; : > "$TMP/claude-calls.log"
out=$(PATH="$fb:$PATH" CC_NIGHT_TEST_AUDIT=0 bash "$N" docs/plans/p.md "$nc" 2>&1)
check "night-follow-ups-without-full-run: a project with no full tier still gets the follow-ups" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/attack milestone'
check "night-cleanup-report: the night run ends with the report of what is left on disk" "$out" '^cleanup report: '
: > "$TMP/claude-calls.log"; out=$(PATH="$fb:$PATH" CC_NIGHT_ATTACK=0 CC_NIGHT_TEST_AUDIT=0 CC_NIGHT_CLEANUP=0 bash "$N" docs/plans/p.md "$nc" 2>&1)
if grep -q -- '/run ' "$TMP/claude-calls.log" && ! grep -q '^cleanup report: ' < <(printf '%s' "$out"); then ok "night-cleanup-off: CC_NIGHT_CLEANUP=0 turns the report off"; else bad "night-cleanup-off: CC_NIGHT_CLEANUP=0 turns the report off" "$out"; fi
np="$TMP/night-prod"; mkdir -p "$np/docs/plans"
printf -- '---\nstatus: draft\ncreated: 2026-12-12\n---\n# P\n## Tasks\n- [ ] T01 x — verify: `true`\n## Log\n' > "$np/docs/plans/p.md"
night_prod() { : > "$TMP/claude-calls.log"; PATH="$fb:$PATH" CC_NIGHT_ATTACK=0 CC_NIGHT_TEST_AUDIT=0 CC_NIGHT_CLEANUP=0 "$@" bash "$N" docs/plans/p.md "$np" >/dev/null 2>&1; }
printf '## 11. Production\n\n| Question | Answer |\n|---|---|\n| Production target (`none` when the repository never deploys) | one region, two instances |\n' > "$np/docs/PROJECT.md"
night_prod env
check "night-runs-prod-target: a repository whose PROJECT.md names a production target gets /prod-check project" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/prod-check project'
night_prod env CC_NIGHT_PROD=0
if grep -q -- '/run ' "$TMP/claude-calls.log" && ! grep -q '/prod-check' "$TMP/claude-calls.log"; then ok "night-prod-off: CC_NIGHT_PROD=0 turns the check off"; else bad "night-prod-off: CC_NIGHT_PROD=0 turns the check off" "$(cat "$TMP/claude-calls.log")"; fi
printf '## 11. Production\n\n| Question | Answer |\n|---|---|\n| Production target (`none` when the repository never deploys) | none |\n' > "$np/docs/PROJECT.md"; printf 'import json\n' > "$np/tool.py"
night_prod env
if grep -q -- '/run ' "$TMP/claude-calls.log" && ! grep -q '/prod-check' "$TMP/claude-calls.log"; then ok "night-skips-prod: target none and no queue client, no /prod-check"; else bad "night-skips-prod: target none and no queue client, no /prod-check" "$(cat "$TMP/claude-calls.log")"; fi
printf 'import pika\n' > "$np/worker.py"
night_prod env
check "night-runs-prod-queue: code that imports a message-queue client gets /prod-check project without a target" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/prod-check project'
cp "$TMP/claude-calls.saved" "$TMP/claude-calls.log" 2>/dev/null
check "night-runs-attack: /attack milestone follows the full run" "$(cat "$TMP/claude-calls.log" 2>/dev/null)" '/attack milestone'
ls "$nr"/docs/plans/FULLRUN-*.md >/dev/null 2>&1 && ok "night-runs-full-tier: the full run follows /run, report next to the plan" || bad "night-runs-full-tier: the full run follows /run, report next to the plan" "$out"

echo "== task tree (check.py)"
tt=$(TASKTREE_TEMPLATE="$TARGET/project-template/tasks" python3 -m unittest -v "$SRC/selftest/test_tasktree.py" 2>&1)
while IFS= read -r line; do
  case "$line" in
    "test_"*" ... ok") ok "${line%% *}" ;;
    "test_"*" ... FAIL"|"test_"*" ... ERROR") bad "${line%% *}" "$(printf '%s' "$tt" | grep -A12 "^[A-Z]*: ${line%% *}" | tail -n +3)" ;;
  esac
done <<< "$tt"
grep -qE '^Ran [1-9]' < <(printf '%s' "$tt") || bad "task tree tests ran" "$tt"

echo "== project check"
pc=$(TASKTREE_TEMPLATE="$TARGET/project-template/tasks" python3 -m unittest -v "$SRC/selftest/test_project_check.py" 2>&1)
while IFS= read -r line; do
  case "$line" in
    "test_"*" ... ok") ok "${line%% *}" ;;
    "test_"*" ... FAIL"|"test_"*" ... ERROR") bad "${line%% *}" "$(printf '%s' "$pc" | grep -A12 "^[A-Z]*: ${line%% *}" | tail -n +3)" ;;
  esac
done <<< "$pc"
grep -qE '^Ran [1-9]' < <(printf '%s' "$pc") || bad "project check tests ran" "$pc"

echo "== full run"
FR="$SRC/fullrun.sh"
frp="$TMP/fullrun"; mkdir -p "$frp/docs"
cat > "$frp/docs/PROJECT.md" <<'EOF'
## 6. Gate checks

### Fast tier

```
true
```

### Full tier

```
echo first
test -f fixed.flag
echo third
```

| Question | Answer |
|---|---|
| How a test is marked full-only here | separate command |
| Fast tier wall time at `T00`, seconds, from the run | 1 |

## 7. Delivery
EOF
fr() { (cd "$frp" && bash "$FR" --out "$frp/report" 2>&1); }
out=$(fr); check "fullrun-keeps-going: every command runs after a failure" "$out" 'fullrun: total=3 pass=2 fail=1 '
check "fullrun-first-report-has-no-history" "$out" 'new_red=1 still_red=0 fixed=0'
out=$(fr); check "fullrun-diff-vs-previous: a known red stays known" "$out" 'new_red=0 still_red=1 fixed=0'
touch "$frp/fixed.flag"
out=$(fr); check "fullrun-diff-vs-previous: a repaired command is reported fixed" "$out" 'fail=0 .*fixed=1'
sed -i.bak 's/^echo third$/no-such-tool-xyz --run/' "$frp/docs/PROJECT.md"
out=$(fr); check "fullrun-stale-command: a missing command is stale, not a test failure" "$out" 'stale=1'
check "fullrun-fast-tier-within-budget" "$out" 'fast_doubled=0'
sed -i.bak 's/^true$/sleep 3/' "$frp/docs/PROJECT.md"
out=$(fr); check "fullrun-fast-tier-doubled: a fast tier past twice its T00 time is a finding" "$out" 'fast_doubled=1'
fa="$TMP/fullrun-attrs"; mkdir -p "$fa/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\n#: budget=30s reason=x\necho one\n#: colour=blue\necho two\n```\n\n## 7. Delivery\n' > "$fa/docs/PROJECT.md"
out=$(cd "$fa" && bash "$FR" --out "$fa/r" 2>&1)
check "fullrun-attrs-parsed: an attribute line is not run as a command" "$out" 'fullrun: total=2 pass=2 '
check "fullrun-unknown-attr: an unknown attribute key is a finding" "$(cat "$fa"/r/FULLRUN-*.md 2>/dev/null)" 'colour'
awk -F'\t' 'NF >= 3 && $3 ~ /^[0-9]+$/ {ok=1} END {exit !ok}' "$fa"/r/FULLRUN-*.tsv 2>/dev/null && ok "fullrun-duration-recorded: the tsv carries seconds per command" || bad "fullrun-duration-recorded: the tsv carries seconds per command" "$(cat "$fa"/r/FULLRUN-*.tsv 2>/dev/null)"
ft="$TMP/fullrun-timeout"; mkdir -p "$ft/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\n#: budget=1s\nbash -c "sleep 31.25 & wait"\nsleep ${FR_SLEEP:-1}\n```\n\n## 7. Delivery\n' > "$ft/docs/PROJECT.md"
t0=$(date +%s); out=$(cd "$ft" && bash "$FR" --out "$ft/r" 2>&1); el=$(( $(date +%s) - t0 ))
check "fullrun-timeout: a command over its budget is reported timeout" "$out" 'timeout=1 '
[ "$el" -le 9 ] && ok "fullrun-timeout: stopped within budget + 5 s (${el}s)" || bad "fullrun-timeout: stopped within budget + 5 s" "${el}s"
pgrep -f 'sleep 31.25' >/dev/null && bad "fullrun-timeout: the process group is gone" "$(pgrep -fl 'sleep 31.25')" || ok "fullrun-timeout: the process group is gone"
out=$(cd "$ft" && FR_SLEEP=6 FULLRUN_MIN_BUDGET=1 bash "$FR" --out "$ft/r" 2>&1)
check "fullrun-default-budget-from-history: twice the last pass, then timeout" "$out" 'timeout=2 '
fe="$TMP/fullrun-empty"; mkdir -p "$fe/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\n#: expect="test -s mutants.json"\necho "mutation run produced nothing" > mutants.log\n#: expect="grep -q killed mutants2.json"\necho killed > mutants2.json\n```\n\n## 7. Delivery\n' > "$fe/docs/PROJECT.md"
out=$(cd "$fe" && bash "$FR" --out "$fe/r" 2>&1)
check "fullrun-empty: exit 0 with a failed expect= is empty, not pass" "$out" 'pass=1 .*empty=1 '
fs="$TMP/fullrun-shards"; mkdir -p "$fs/docs"
cat > "$fs/docs/PROJECT.md" <<'EOF'
## 6. Gate checks

### Full tier

```
#: shards=4
echo {shard} >> canary-started.log; exit 1
#: shards=3 parallel=3
sleep 2; echo {shard}/{shards} >> parallel-done.log
#: shards=6 parallel=1
echo {shard} >> sig-started.log; [ {shard} -eq 1 ] || { echo "ERROR: database is locked (attempt {shard})"; exit 1; }
```

## 7. Delivery
EOF
t0=$(date +%s); out=$(cd "$fs" && bash "$FR" --out "$fs/r" 2>&1); el=$(( $(date +%s) - t0 ))
[ "$(cat "$fs/canary-started.log" 2>/dev/null)" = "1" ] && ok "fullrun-canary-stops-fanout: only the canary shard started" || bad "fullrun-canary-stops-fanout: only the canary shard started" "$(cat "$fs/canary-started.log" 2>/dev/null | tr '\n' ' ')"
[ "$(sort "$fs/parallel-done.log" 2>/dev/null | tr '\n' ' ')" = "1/3 2/3 3/3 " ] && ok "fullrun-shards-run: every shard ran once with its index" || bad "fullrun-shards-run: every shard ran once with its index" "$(cat "$fs/parallel-done.log" 2>/dev/null)"
[ "$el" -le 9 ] && ok "fullrun-shards-run: the fan-out runs in parallel (${el}s)" || bad "fullrun-shards-run: the fan-out runs in parallel" "${el}s for canary 2s + 2 shards of 2s in parallel"
[ "$(tr '\n' ' ' < "$fs/sig-started.log" 2>/dev/null)" = "1 2 3 " ] && ok "fullrun-same-signature-stops: two failures with one cause stop the rest" || bad "fullrun-same-signature-stops: two failures with one cause stop the rest" "$(tr '\n' ' ' < "$fs/sig-started.log" 2>/dev/null)"
check "fullrun-shards: skipped shards are counted" "$out" 'skipped=6'
fc="$TMP/fullrun-census"; mkdir -p "$fc/docs" "$fc/bin"
cat > "$fc/bin/fakejunit" <<'EOF'
#!/usr/bin/env bash
out=$1; shift; times=$1; shift
{ printf '<?xml version="1.0"?><testsuite>'; for _ in $(seq "$times"); do for t in "$@"; do printf '<testcase classname="t" name="%s"/>' "$t"; done; done; printf '</testsuite>'; } > "$out"
EOF
chmod +x "$fc/bin/fakejunit"
cat > "$fc/docs/PROJECT.md" <<EOF
## 6. Gate checks

### Full tier

\`\`\`
#: shards=4 report=all-{shard}.xml list="printf 't::a\\nt::b\\nt::c\\nt::d\\n'"
echo {shard} >> census-started.log; $fc/bin/fakejunit all-{shard}.xml 1 a b c d
#: report=thrice.xml list="printf 't::a\\nt::b\\n'"
$fc/bin/fakejunit thrice.xml 3 a b
#: report=ok.xml list="printf 't::a\\nt::b\\n'"
$fc/bin/fakejunit ok.xml 1 a b
echo no report here
\`\`\`

## 7. Delivery
EOF
out=$(cd "$fc" && bash "$FR" --out "$fc/r" 2>&1)
[ "$(cat "$fc/census-started.log" 2>/dev/null)" = "1" ] && ok "fullrun-census-dup-stops: a canary shard that ran every test stops the fan-out" || bad "fullrun-census-dup-stops: a canary shard that ran every test stops the fan-out" "$(tr '\n' ' ' < "$fc/census-started.log" 2>/dev/null) / $out"
check "fullrun-census-dup: three executions per test is dup" "$out" 'dup=2 '
check "fullrun-census-clean: one execution per test passes" "$out" 'pass=2 '
check "fullrun-census-skip-finding: a command without report= is reported unverifiable" "$(cat "$fc"/r/FULLRUN-*.md 2>/dev/null)" 'census SKIP'
fb2="$TMP/fullrun-budget-total"; mkdir -p "$fb2/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\nsleep 2\nsleep 1\n```\n\n| Question | Answer |\n|---|---|\n| Full tier budget, minutes, whole run | 0.03 |\n\n## 7. Delivery\n' > "$fb2/docs/PROJECT.md"
out=$(cd "$fb2" && bash "$FR" --out "$fb2/r" 2>&1)
check "fullrun-over-budget: a full run longer than its declared budget is a finding" "$out" 'full_over_budget=1'
sed -i.bak 's/| 0.03 |/| 60 |/' "$fb2/docs/PROJECT.md"; out=$(cd "$fb2" && bash "$FR" --out "$fb2/r" 2>&1)
check "fullrun-within-budget" "$out" 'full_over_budget=0'
fx="$TMP/fullrun-stop"; mkdir -p "$fx/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\nbash -c "sleep 33.5 & wait"\necho second >> second.log\n```\n\n## 7. Delivery\n' > "$fx/docs/PROJECT.md"
(cd "$fx" && bash "$FR" --out "$fx/r" > "$fx/run.out" 2>&1 &)
sleep 2
out=$(cd "$fx" && bash "$FR" --stop 2>&1); sleep 2
pgrep -f 'sleep 33.5' >/dev/null && bad "fullrun-stop: the running full run and its children are stopped" "$(pgrep -fl 'sleep 33.5') / $out" || ok "fullrun-stop: the running full run and its children are stopped"
[ ! -f "$fx/second.log" ] && ok "fullrun-stop: nothing after the stop is started" || bad "fullrun-stop: nothing after the stop is started" "second.log exists"
[ ! -f "$fx/child.pid" ] && ok "fullrun-state-not-in-project-root" || bad "fullrun-state-not-in-project-root" "child.pid in the project root"
ff="$TMP/fastrun"; mkdir -p "$ff/docs"
cat > "$ff/docs/PROJECT.md" <<EOF
## 6. Gate checks

### Fast tier

\`\`\`
#: report=fast.xml list="printf 't::a\\nt::b\\n'"
$fc/bin/fakejunit fast.xml 3 a b
\`\`\`

### Full tier

\`\`\`
true
\`\`\`

## 7. Delivery
EOF
out=$(cd "$ff" && bash "$FR" --tier fast --out "$ff/r" 2>&1); rc=$?
check "fastrun-census-dup: the fast tier is censused too" "$out" 'dup=1 '
[ "$rc" -ne 0 ] && ok "fastrun-census-dup: a duplicated fast run exits non-zero" || bad "fastrun-census-dup: a duplicated fast run exits non-zero" "exit $rc"
ls "$ff"/r/FASTRUN-*.tsv >/dev/null 2>&1 && ! ls "$ff"/r/FULLRUN-* >/dev/null 2>&1 && ok "fastrun-separate-history: fast runs keep their own reports" || bad "fastrun-separate-history: fast runs keep their own reports" "$(ls "$ff/r" 2>&1)"
fm="$TMP/fullrun-mem"; mkdir -p "$fm/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\npython3 -c "import time; b = bytearray(160 * 1024 * 1024); b[::4096] = b\\"x\\" * len(b[::4096]); time.sleep(2.5)"\n```\n\n## 7. Delivery\n' > "$fm/docs/PROJECT.md"
out=$(cd "$fm" && bash "$FR" --out "$fm/r" 2>&1)
peak=$(awk -F'\t' 'NF >= 4 {print $4}' "$fm"/r/FULLRUN-*.tsv 2>/dev/null | head -1)
[ -n "$peak" ] && [ "$peak" -ge 120 ] && ok "fullrun-peak-mem: the peak of the process group is recorded (${peak} MiB)" || bad "fullrun-peak-mem: the peak of the process group is recorded" "tsv: $(cat "$fm"/r/FULLRUN-*.tsv 2>/dev/null)"
fmb="$TMP/fullrun-mem-budget"; mkdir -p "$fmb/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\n#: mem=60M\npython3 -c "import time; b = bytearray(160 * 1024 * 1024); b[::4096] = b\\"x\\" * len(b[::4096]); time.sleep(20)"\n```\n\n## 7. Delivery\n' > "$fmb/docs/PROJECT.md"
t0=$(date +%s); out=$(cd "$fmb" && bash "$FR" --out "$fmb/r" 2>&1); el=$(( $(date +%s) - t0 ))
check "fullrun-mem-budget: a command over mem= is reported mem" "$out" 'mem=1 '
[ "$el" -le 10 ] && ok "fullrun-mem-budget: it is stopped, not waited out (${el}s)" || bad "fullrun-mem-budget: it is stopped, not waited out" "${el}s"
sed -i.bak 's/^#: mem=60M$//' "$fmb/docs/PROJECT.md"
out=$(cd "$fmb" && FULLRUN_RAM_BYTES=$((100 * 1024 * 1024)) bash "$FR" --out "$fmb/r" 2>&1)
if [ -r /proc/self/smaps_rollup ]; then
  check "fullrun-mem-default: without mem= the budget is 75% of RAM (PSS: enforced)" "$out" 'mem=1 '
else
  check "fullrun-mem-default: without mem= the budget is 75% of RAM (RSS: a finding, not a stop)" "$(cat "$fmb"/r/FULLRUN-*.md 2>/dev/null)" 'over the default budget'
fi
fl="$TMP/fullrun-leftover"; mkdir -p "$fl/docs" "$fl/dbs"
cat > "$fl/docs/PROJECT.md" <<'EOF'
## 6. Gate checks

### Full tier

```
#: leftover="ls dbs | wc -l"
touch dbs/test_$$_a dbs/test_$$_b
#: leftover="ls dbs | wc -l"
touch dbs/tmp_x && rm dbs/tmp_x
#: leftover="echo none"
true
```

## 7. Delivery
EOF
out=$(cd "$fl" && bash "$FR" --out "$fl/r" 2>&1); rep=$(cat "$fl"/r/FULLRUN-*.md 2>/dev/null)
check "fullrun-leftover: a command that leaves resources behind is named with the delta" "$rep" 'leaves 2 '
grep -q 'tmp_x.*leaves' < <(printf '%s' "$rep" | sed -n '/^## Findings/,$p') && bad "fullrun-leftover: a command that cleans up is not named" "$rep" || ok "fullrun-leftover: a command that cleans up is not named"
check "fullrun-leftover-not-a-number: a leftover command must print a number" "$rep" 'did not print a number'
check "fullrun-leftover: leftovers are a finding, not a red status" "$out" 'fail=0 .*mem=0'
flp="$TMP/fullrun-leftover-par"; mkdir -p "$flp/docs" "$flp/dbs"
cat > "$flp/docs/PROJECT.md" <<'EOF'
## 6. Gate checks

### Full tier

```
#: shards=3 parallel=2 leftover="ls dbs | wc -l"
touch dbs/clean_{shard}; sleep 2; rm dbs/clean_{shard}
#: shards=3 parallel=2 leftover="ls dbs | wc -l"
touch dbs/leak_{shard}; sleep 2; [ {shard} -eq 3 ] || rm dbs/leak_{shard}
```

## 7. Delivery
EOF
(cd "$flp" && bash "$FR" --out "$flp/r" >/dev/null 2>&1); findings=$(sed -n '/^## Findings/,$p' "$flp"/r/FULLRUN-*.md 2>/dev/null | grep 'leaves')
grep -q 'clean_' < <(printf '%s' "$findings") && bad "fullrun-leftover-parallel-no-false-finding: shards that clean up are not reported" "$findings" || ok "fullrun-leftover-parallel-no-false-finding: shards that clean up are not reported"
[ "$(printf '%s\n' "$findings" | grep -c 'leak_')" -eq 1 ] && ok "fullrun-leftover-parallel-leak: one leaking shard gives one finding for the command" || bad "fullrun-leftover-parallel-leak: one leaking shard gives one finding for the command" "$findings"
fsh="$TMP/fullrun-mem-shared"; mkdir -p "$fsh/docs"
cat > "$fsh/fork.py" <<'EOF'
import multiprocessing as mp
import time

buf = bytearray(200 * 1024 * 1024)
buf[::4096] = b"x" * len(buf[::4096])


def reader(_):
    total = sum(buf[::4096])
    time.sleep(3)
    return total


if __name__ == "__main__":
    with mp.get_context("fork").Pool(4) as pool:
        print(pool.map(reader, range(4)))
EOF
printf '## 6. Gate checks\n\n### Full tier\n\n```\npython3 fork.py\n```\n\n## 7. Delivery\n' > "$fsh/docs/PROJECT.md"
out=$(cd "$fsh" && FULLRUN_RAM_BYTES=$((800 * 1024 * 1024)) bash "$FR" --out "$fsh/r" 2>&1)
check "fullrun-mem-shared-fork: shared pages after fork do not stop a run under the default budget" "$out" 'pass=1 .*mem=0 '
flm="$TMP/fullrun-lowmem"; mkdir -p "$flm/docs"
printf '## 6. Gate checks\n\n### Full tier\n\n```\nsleep 1.5\n```\n\n## 7. Delivery\n' > "$flm/docs/PROJECT.md"
(cd "$flm" && FULLRUN_LOW_MEM_PCT=100 bash "$FR" --out "$flm/r" >/dev/null 2>&1)
check "fullrun-machine-low-memory: the machine's lowest available memory during a command is reported, low is a finding" "$(cat "$flm"/r/FULLRUN-*.md 2>/dev/null)" 'machine memory available fell to'
ls "$frp/report"/FULLRUN-*.md >/dev/null 2>&1 && ok "fullrun writes its report into --out" || bad "fullrun writes its report into --out" "$(ls "$frp/report" 2>&1)"

echo "== skill references"
for ref in "$TARGET/skills/attack/catalogs.md" "$TARGET/skills/pgsql-slow-queries/reference.md" "$TARGET/skills/bulk-data-check/reference.md" "$TARGET/skills/prod-check/reference.md"; do
  name=$(basename "$(dirname "$ref")")
  if [ ! -f "$ref" ]; then bad "$name reference exists" "missing $ref"; continue; fi
  nourl=$(grep -nE '^\s*- ' "$ref" | grep -vE 'https?://' | head -3)
  [ -z "$nourl" ] && ok "$name reference: every item carries a URL" || bad "$name reference: every item carries a URL" "$nourl"
  grep -qE 'retrieved [0-9]{4}-[0-9]{2}-[0-9]{2}' "$ref" && ok "$name reference: dated" || bad "$name reference: dated" "no 'retrieved YYYY-MM-DD'"
done

echo "== full run engine (census, timing)"
fr_dir="$TARGET/fullrun"
if [ "$TARGET" != "$SRC" ]; then
  [ -f "$fr_dir/engine.py" ] && ok "installed: fullrun engine present" || bad "installed: fullrun engine present" "missing $fr_dir/engine.py"
  for w in "$TARGET/bin/cc-fullrun" "$HOME/bin/cc-fullrun"; do
    [ -x "$w" ] || continue
    wd="$TMP/installed-fullrun"; mkdir -p "$wd/docs"; printf '## 6. Gate checks\n\n### Full tier\n\n```\ntrue\n```\n\n## 7. x\n' > "$wd/docs/PROJECT.md"
    check "installed: $w finds its engine" "$(cd "$wd" && env -u CLAUDE_CONFIG_DIR bash "$w" --out "$wd/r" 2>&1)" 'fullrun: total=1 pass=1'
    break
  done
fi
[ -d "$fr_dir" ] || fr_dir="$SRC/fullrun"
gc_py="$H/worktree-gc.py"; [ -f "$gc_py" ] || gc_py="$SRC/hooks/worktree-gc.py"
gt=$(WORKTREE_GC="$gc_py" python3 -m unittest -v "$SRC/selftest/test_worktree_gc.py" 2>&1)
while IFS= read -r line; do
  case "$line" in
    "test_"*" ... ok") ok "worktree-gc: ${line%% *}" ;;
    "test_"*" ... FAIL"|"test_"*" ... ERROR") bad "worktree-gc: ${line%% *}" "$(printf '%s' "$gt" | grep -A12 "^[A-Z]*: ${line%% *}" | tail -n +3)" ;;
  esac
done <<< "$gt"
ft=$(FULLRUN_DIR="$fr_dir" python3 -m unittest -v "$SRC/selftest/test_fullrun.py" 2>&1)
while IFS= read -r line; do
  case "$line" in
    "test_"*" ... ok") ok "${line%% *}" ;;
    "test_"*" ... FAIL"|"test_"*" ... ERROR") bad "${line%% *}" "$(printf '%s' "$ft" | grep -A12 "^[A-Z]*: ${line%% *}" | tail -n +3)" ;;
  esac
done <<< "$ft"
grep -qE '^Ran [1-9]' < <(printf '%s' "$ft") || bad "full run engine tests ran" "$ft"

unit_results(){
  local prefix=$1 out=$2 line red=0
  while IFS= read -r line; do
    case "$line" in
      "test_"*" ... ok") ok "$prefix: ${line%% *}" ;;
      "test_"*" ... FAIL"|"test_"*" ... ERROR") red=1; bad "$prefix: ${line%% *}" "$(printf '%s' "$out" | grep -A12 "^[A-Z]*: ${line%% *}" | tail -n +3)" ;;
    esac
  done <<< "$out"
  if [ "$red" -eq 0 ] && ! grep -qE '^OK' < <(printf '%s' "$out"); then bad "$prefix: the test run ends OK" "$(printf '%s' "$out" | tail -n 8)"; fi
}

echo "== per-task budget"
pt_dir="$TARGET/pertask"
if [ "$TARGET" != "$SRC" ]; then
  [ -f "$pt_dir/cli.py" ] && ok "installed: pertask package present" || bad "installed: pertask package present" "missing $pt_dir/cli.py"
  for w in "$TARGET/bin/cc-pertask" "$HOME/bin/cc-pertask"; do
    [ -x "$w" ] || continue
    wd="$TMP/installed-pertask"; mkdir -p "$wd"
    check "installed: $w finds its package" "$(cd "$wd" && env -u CLAUDE_CONFIG_DIR bash "$w" status --plan plan.md 2>&1)" '^pertask: .* 0 deferred'
    break
  done
fi
[ -d "$pt_dir" ] || pt_dir="$SRC/pertask"
unit_results "pertask" "$(PERTASK_DIR="$pt_dir" python3 -m unittest -v "$SRC/selftest/test_pertask.py" 2>&1)"

echo "== session timing"
st_dir="$TARGET/sessiontime"
if [ "$TARGET" != "$SRC" ]; then
  [ -f "$st_dir/cli.py" ] && ok "installed: sessiontime package present" || bad "installed: sessiontime package present" "missing $st_dir/cli.py"
  if [ "$TARGET" = "$HOME/.claude" ]; then st_cmd="$HOME/bin/cc-sessiontime"; else st_cmd="$TARGET/bin/cc-sessiontime"; fi
  if [ -x "$st_cmd" ]; then
    wd="$TMP/installed-sessiontime"; mkdir -p "$wd"; : > "$wd/plan.md"
    check "installed: $st_cmd finds its package" "$(cd "$wd" && env -u CLAUDE_CONFIG_DIR bash "$st_cmd" --plan plan.md 2>&1)" '^timing: '
  else bad "installed: cc-sessiontime command present" "no executable $st_cmd"; fi
fi
[ -d "$st_dir" ] || st_dir="$SRC/sessiontime"
unit_results "sessiontime" "$(SESSIONTIME_DIR="$st_dir" python3 -m unittest -v "$SRC/selftest/test_sessiontime.py" 2>&1)"

echo "== leftovers collector"
cl_dir="$TARGET/cleanup"
if [ "$TARGET" != "$SRC" ]; then
  [ -f "$cl_dir/cli.py" ] && ok "installed: cleanup package present" || bad "installed: cleanup package present" "missing $cl_dir/cli.py"
  if [ "$TARGET" = "$HOME/.claude" ]; then cl_cmd="$HOME/bin/cc-cleanup"; else cl_cmd="$TARGET/bin/cc-cleanup"; fi
  if [ -x "$cl_cmd" ]; then
    wd="$TMP/installed-cleanup"; mkdir -p "$wd"; git -C "$wd" init -q
    check "installed: $cl_cmd finds its package" "$(cd "$wd" && env -u CLAUDE_CONFIG_DIR bash "$cl_cmd" --report 2>&1)" '^cleanup report: '
  else bad "installed: cc-cleanup command present" "no executable $cl_cmd"; fi
fi
[ -d "$cl_dir" ] || cl_dir="$SRC/cleanup"
unit_results "cleanup" "$(CLEANUP_DIR="$cl_dir" python3 -m unittest -v "$SRC/selftest/test_cleanup.py" 2>&1)"

echo "== per-task rules"
RC="$TARGET/CLAUDE.md"; RT="$TARGET/project-template"; RS="$TARGET/skills"
names(){ local name=$1 file=$2 pattern=$3; if grep -qE -- "$pattern" "$file" 2>/dev/null; then ok "$name"; else bad "$name" "no '$pattern' in ${file#"$TARGET"/}"; fi; }
lacks(){ local name=$1 file=$2 pattern=$3 hit; hit=$(grep -nE -- "$pattern" "$file" 2>/dev/null | head -2); if [ -f "$file" ] && [ -z "$hit" ]; then ok "$name"; else bad "$name" "${hit:-missing ${file#"$TARGET"/}}"; fi; }
names "rules-pertask-contract-deferred: a skipped check is run with cc-pertask record" "$RC" 'cc-pertask record'
names "rules-pertask-contract-close: cc-pertask status proves nothing is owed" "$RC" 'cc-pertask status'
names "rules-pertask-template-fast-tier: the fast tier names cc-pertask" "$RT/docs/PROJECT.md" 'cc-pertask'
names "rules-pertask-template-agents: AGENTS.md names cc-pertask" "$RT/AGENTS.md" 'cc-pertask'
for skill in plan run run-task task intake test; do
  names "rules-pertask-skill-$skill: /$skill names cc-pertask" "$RS/$skill/SKILL.md" 'cc-pertask'
done
names "rules-pertask-skill-plan-measure: T00 measures the gate set" "$RS/plan/SKILL.md" 'cc-pertask record'
names "rules-pertask-skill-run-close: the plan closes on cc-pertask status" "$RS/run/SKILL.md" 'cc-pertask status'
lacks "rules-pertask-retired-template: the fast tier is no longer copied into every verify line" "$RT/docs/PROJECT.md" 'copies them into every'
lacks "rules-pertask-retired-intake: the fast tier is no longer copied into every verify line" "$RS/intake/SKILL.md" 'copies them into every'
lacks "rules-pertask-retired-test: the ratchet is no longer in every verify line" "$RS/test/SKILL.md" "every task's verify line includes it"
if [ "$TARGET" = "$SRC" ]; then
  names "rules-pertask-docs-behavior: BEHAVIOR.md names cc-pertask" "$SRC/BEHAVIOR.md" 'cc-pertask'
  names "rules-pertask-docs-readme: README.md names cc-pertask" "$SRC/README.md" 'cc-pertask'
  lacks "rules-pertask-retired-behavior: the fast tier is no longer copied into every task" "$SRC/BEHAVIOR.md" 'copies them into every'
fi
names "rules-no-gate-task-contract: a no-logic plan carries no heavy-suite task" "$RC" 'no-logic'
names "rules-no-gate-task-plan: /plan forbids a heavy-suite task in a no-logic plan" "$RS/plan/SKILL.md" 'no-logic'
names "rules-no-gate-task-task: /task forbids a heavy-suite VERIFY item in a no-logic task" "$RS/task/SKILL.md" 'no-logic'

echo "== fewer tests rules"
RA="$TARGET/agents"
names "rules-fewer-contract-module: before a mark only the tests of the touched module run" "$RC" 'touched module'
names "rules-fewer-contract-stub: a stub is not a test" "$RC" 'stub'
names "rules-fewer-contract-duplicate: an existing test is extended, not repeated" "$RC" 'duplicate'
lacks "rules-fewer-contract-retired: the gate set is not run before every mark" "$RC" 'cc-pertask run'
names "rules-fewer-agents-module: AGENTS.md names the tests of the touched module" "$RT/AGENTS.md" 'touched module'
names "rules-fewer-agents-stub: AGENTS.md forbids a stub" "$RT/AGENTS.md" 'stub'
lacks "rules-fewer-agents-retired: AGENTS.md does not run the gate set before every mark" "$RT/AGENTS.md" 'cc-pertask run'
names "rules-fewer-template-module-row: PROJECT.md carries the module-test row" "$RT/docs/PROJECT.md" '^\| Unit tests of one module'
lacks "rules-fewer-template-retired: PROJECT.md has no per-task limit row" "$RT/docs/PROJECT.md" 'Per-task limit for gate checks'
for skill in plan run run-task task; do
  names "rules-fewer-skill-$skill: /$skill names the tests of the touched module" "$RS/$skill/SKILL.md" 'touched module'
done
for skill in plan run-task task intake; do
  lacks "rules-fewer-skill-$skill-retired: /$skill does not send the gate set through cc-pertask run" "$RS/$skill/SKILL.md" 'cc-pertask run'
done
names "rules-fewer-run-fresh: /run does not repeat a green run on an unchanged tree" "$RS/run/SKILL.md" 'unchanged tree'
names "rules-fewer-run-task-note: /run-task notes uncovered critical code instead of writing an unplanned test" "$RS/run-task/SKILL.md" 'uncovered critical code'
lacks "rules-fewer-run-task-retired: /run-task writes no test the task line did not name" "$RS/run-task/SKILL.md" 'write the test anyway'
names "rules-fewer-intake-module-row: /intake asks the module-test command" "$RS/intake/SKILL.md" 'Unit tests of one module'
lacks "rules-fewer-intake-retired: /intake asks no per-task limit" "$RS/intake/SKILL.md" 'Per-task limit'
names "rules-fewer-test-prune: /test executes an agreed removal list" "$RS/test/SKILL.md" 'prune'
names "rules-fewer-audit-list: /test-audit writes the removal list" "$RS/test-audit/SKILL.md" 'Removal list'
names "rules-fewer-auditor-list: test-auditor writes the removal list" "$RA/test-auditor.md" 'Removal list'
names "rules-fewer-reviewer-stub: the reviewer reports a stub" "$RA/reviewer.md" 'stub'
names "rules-fewer-reviewer-duplicate: the reviewer reports a duplicate" "$RA/reviewer.md" 'duplicate'

echo "== lean rules"
LEVEL_ROW='Test coverage level'
both(){ local name=$1 file=$2; if grep -q -- '`standard`' "$file" 2>/dev/null && grep -q -- '`release`' "$file" 2>/dev/null; then ok "$name"; else bad "$name" "no \`standard\` and \`release\` in ${file#"$TARGET"/}"; fi; }
names "rules-lean-contract-level: the contract names the level row" "$RC" "$LEVEL_ROW"
names "rules-lean-contract-default: the contract names the smallest level" "$RC" '`critical`'
names "rules-lean-contract-bug: a fixed bug gets its test at every level" "$RC" 'every level'
both "rules-lean-contract-ratchet: the contract names the levels that hold the ratchet" "$RC"
lacks "rules-lean-contract-retired: the unconditional test rule is gone" "$RC" 'A behaviour change is not done until a test covers it'
names "rules-lean-agents-level: AGENTS.md names the level row" "$RT/AGENTS.md" "$LEVEL_ROW"
lacks "rules-lean-agents-retired: the unconditional test rule is gone from AGENTS.md" "$RT/AGENTS.md" 'seen failing before the change\. Coverage may not fall'
names "rules-lean-template-row: PROJECT.md carries the level row, critical by default" "$RT/docs/PROJECT.md" '^\| Test coverage level \(critical / standard / release\) \| critical \|'
both "rules-lean-template-levels: PROJECT.md describes the other two levels" "$RT/docs/PROJECT.md"
names "rules-lean-intake-question: /intake asks the level" "$RS/intake/SKILL.md" "$LEVEL_ROW"
names "rules-lean-intake-default: /intake offers critical first, recommended" "$RS/intake/SKILL.md" 'critical.*\(Recommended\)'
if grep -q -- "$LEVEL_ROW" < <(sed -n '/^## 2a\./,/^## 3\./p' "$RS/intake/SKILL.md" 2>/dev/null); then ok "rules-lean-intake-refresh: /intake refresh asks the level when the row is absent"; else bad "rules-lean-intake-refresh: /intake refresh asks the level when the row is absent" "no '$LEVEL_ROW' in section 2a"; fi
for skill in plan run-task run test task verify-task; do
  names "rules-lean-skill-$skill: /$skill reads the level row" "$RS/$skill/SKILL.md" "$LEVEL_ROW"
done
names "rules-lean-plan-no-test: a task line without a test says why" "$RS/plan/SKILL.md" 'no test \(critical level'
names "rules-lean-test-proposes: /test proposes before it writes" "$RS/test/SKILL.md" 'AskUserQuestion'
names "rules-lean-test-plan-silent: /test asks nothing inside a running plan" "$RS/test/SKILL.md" 'status: running'
both "rules-lean-test-ratchet: /test names the levels that get the ratchet" "$RS/test/SKILL.md"
names "rules-lean-task-item: /task writes reverse control for critical code" "$RS/task/SKILL.md" 'critical code'
names "rules-lean-task-upgrade: /task compares the tree's validator with the template" "$RS/task/SKILL.md" 'cmp -s'
names "rules-lean-verifier-agent: the verifier reads the level row" "$TARGET/agents/verifier.md" "$LEVEL_ROW"
names "rules-lean-verifier-skill: /verify-task judges a missing test by critical code" "$RS/verify-task/SKILL.md" 'critical code'
names "rules-lean-tree-readme: tasks/README.md names the level row" "$RT/tasks/README.md" "$LEVEL_ROW"
names "rules-lean-tree-protocol: tasks/PROTOCOL.md names the level row" "$RT/tasks/PROTOCOL.md" "$LEVEL_ROW"
if [ "$TARGET" = "$SRC" ]; then
  names "rules-lean-docs-behavior: BEHAVIOR.md names the level row" "$SRC/BEHAVIOR.md" "$LEVEL_ROW"
  names "rules-lean-docs-readme: README.md names the level row" "$SRC/README.md" "$LEVEL_ROW"
  names "rules-lean-docs-harness: HARNESS.md names the level row" "$SRC/HARNESS.md" "$LEVEL_ROW"
fi

echo "== rules: bulk data"
for f in "$RC" "$RT/AGENTS.md"; do
  w=contract; [ "$f" = "$RT/AGENTS.md" ] && w=agents
  names "rules-bulk-$w-term: names bulk data" "$f" 'Bulk data'
  names "rules-bulk-$w-loop: no per-element interpreted loop" "$f" 'per-element'
  names "rules-bulk-$w-kernel: a path-dependent loop goes into a compiled kernel" "$f" 'compiled kernel'
  names "rules-bulk-$w-batches: state carried across batch borders" "$f" 'across batch borders'
  names "rules-bulk-$w-money: money stays in integer minor units" "$f" 'integer minor units'
  names "rules-bulk-$w-equivalence: a vectorised rewrite is tested against the plain loop" "$f" 'against the plain loop'
  names "rules-bulk-$w-measure: time and peak memory at the stated size" "$f" 'time and peak memory'
  names "rules-bulk-$w-reference: points to the reference" "$f" 'bulk-data-check/reference\.md'
done
BS="$RS/bulk-data-check/SKILL.md"; BA="$TARGET/agents/bulk-checker.md"
names "rules-bulk-skill-agent: /bulk-data-check delegates to bulk-checker" "$BS" 'bulk-checker'
names "rules-bulk-skill-scope: /bulk-data-check takes diff, a path or project" "$BS" 'diff.*project'
names "rules-bulk-skill-confirmed: CONFIRMED findings become fix tasks" "$BS" 'CONFIRMED.*task'
names "rules-bulk-skill-plausible: PLAUSIBLE findings go to NOTES.md" "$BS" 'PLAUSIBLE.*NOTES\.md'
names "rules-bulk-skill-block: BLOCK holds the task" "$BS" 'BLOCK'
names "rules-bulk-skill-reference: /bulk-data-check cites the reference" "$BS" 'reference\.md'
names "rules-bulk-agent-model: bulk-checker runs on Sonnet" "$BA" '^model: sonnet'
names "rules-bulk-agent-tools: bulk-checker has read-only tools" "$BA" '^tools: Read, Grep, Glob, Bash$'
names "rules-bulk-agent-where: the report has WHERE lines" "$BA" 'WHERE:'
names "rules-bulk-agent-why: the report has WHY BAD lines" "$BA" 'WHY BAD:'
names "rules-bulk-agent-direction: the report has DIRECTION lines" "$BA" 'DIRECTION:'
names "rules-bulk-agent-confirmed: CONFIRMED only for a path read line by line" "$BA" 'CONFIRMED only'
names "rules-bulk-agent-declared: severity follows the declared size" "$BA" 'declared'
names "rules-bulk-agent-kernel: a loop inside a compiled kernel is not a finding" "$BA" 'compiled kernel'
names "rules-bulk-agent-tools-used: the report ends with TOOLS USED" "$BA" 'TOOLS USED'
names "rules-bulk-plan-question: /plan asks the largest input and the RAM budget" "$RS/plan/SKILL.md" 'RAM budget'
names "rules-bulk-plan-measure: /plan writes the measurement into the verify" "$RS/plan/SKILL.md" 'peak memory'
names "rules-bulk-run-task-log: /run-task logs time and peak memory" "$RS/run-task/SKILL.md" 'peak memory'
names "rules-bulk-run-task-equivalence: /run-task tests a vectorised rewrite against the plain loop" "$RS/run-task/SKILL.md" 'against the plain loop'
names "rules-bulk-run-review: /run runs /bulk-data-check diff beside the reviewer" "$RS/run/SKILL.md" '/bulk-data-check diff'
names "rules-bulk-run-night: /run names the night switch" "$RS/run/SKILL.md" 'CC_NIGHT_BULK'
for skill in plan run-task run; do
  lacks "rules-bulk-neutral-$skill: /$skill names no data library" "$RS/$skill/SKILL.md" 'numpy|pandas|numba|polars|pyarrow'
done

echo "== leftovers rules"
names "rules-leftovers-contract-declared: the contract sends what a session creates to the plan's scratch or its Leftovers section" "$RC" 'Leftovers'
names "rules-leftovers-contract-close: the contract closes a plan with cc-cleanup" "$RC" 'cc-cleanup'
names "rules-leftovers-contract-compressed: the contract stores data kept for later compressed" "$RC" 'compressed'
names "rules-leftovers-agents-declared: AGENTS.md names the Leftovers section" "$RT/AGENTS.md" 'Leftovers'
names "rules-leftovers-agents-compressed: AGENTS.md stores data kept for later compressed" "$RT/AGENTS.md" 'compressed'

echo "== production rules"
PS="$RS/prod-check/SKILL.md"; PA="$TARGET/agents/prod-checker.md"; PRODUCTS='[Rr]edis|[Mm]emcached|[Rr]abbit[Mm][Qq]|[Kk]afka|[Pp]g[Bb]ouncer|[Gg]unicorn|[Uu]vicorn'
names "rules-prod-contract-storage: the storage class is chosen by the access pattern and recorded" "$RC" 'storage class'
names "rules-prod-contract-key: a message and a retried write carry an idempotency key" "$RC" 'idempotency key'
names "rules-prod-contract-section: the contract has a Production section" "$RC" '^## Production'
names "rules-prod-contract-budget: a connection budget is written before the deploy" "$RC" 'connection budget'
names "rules-prod-contract-metrics: the service exposes /metrics" "$RC" '/metrics'
names "rules-prod-contract-boundary: data stores and the backend sit on a private network" "$RC" 'private network'
names "rules-prod-contract-minimum: schema changes go through migrations" "$RC" 'migrations'
names "rules-prod-agents-pointer: AGENTS.md points to /prod-check" "$RT/AGENTS.md" 'prod-check'
names "rules-prod-template-section: PROJECT.md has the Production section" "$RT/docs/PROJECT.md" '^## 11\. Production'
names "rules-prod-template-target: PROJECT.md asks the production target" "$RT/docs/PROJECT.md" '^\| Production target'
names "rules-prod-intake-target: /intake asks the production target" "$RS/intake/SKILL.md" 'Production target'
names "rules-prod-plan-storage: /plan records the storage class as a decision" "$RS/plan/SKILL.md" 'storage class'
names "rules-prod-plan-key: /plan puts the idempotency key into the task" "$RS/plan/SKILL.md" 'idempotency key'
names "rules-prod-plan-check: /plan puts /prod-check before a production deploy" "$RS/plan/SKILL.md" 'prod-check'
names "rules-prod-run-task-twice: /run-task tests a consumer with the same message delivered twice" "$RS/run-task/SKILL.md" 'delivered twice'
names "rules-prod-run-review: /run runs /prod-check diff beside the reviewer" "$RS/run/SKILL.md" '/prod-check diff'
names "rules-prod-run-night: /run names the night switch" "$RS/run/SKILL.md" 'CC_NIGHT_PROD'
lacks "rules-prod-neutral-contract: the contract names no product" "$RC" "$PRODUCTS"
for skill in plan run run-task; do
  lacks "rules-prod-neutral-$skill: /$skill names no product" "$RS/$skill/SKILL.md" "$PRODUCTS"
done
names "rules-prod-skill-agent: /prod-check delegates to prod-checker" "$PS" 'prod-checker'
names "rules-prod-skill-scope: /prod-check takes diff, a path or project" "$PS" 'diff.*project'
names "rules-prod-skill-applies: /prod-check answers not applicable without a production target" "$PS" 'not applicable'
names "rules-prod-skill-block: BLOCK holds the task and the deploy" "$PS" 'BLOCK'
names "rules-prod-skill-reference: /prod-check cites the reference" "$PS" 'reference\.md'
names "rules-prod-agent-model: prod-checker runs on Sonnet" "$PA" '^model: sonnet'
names "rules-prod-agent-tools: prod-checker has read-only tools" "$PA" '^tools: Read, Grep, Glob, Bash$'
names "rules-prod-agent-key: prod-checker asks where the idempotency key is enforced" "$PA" 'idempotency key'
names "rules-prod-agent-budget: prod-checker compares the connection budget with the declared rows" "$PA" 'connection budget'
names "rules-prod-agent-applies: the production questions are not applicable without a target" "$PA" 'not applicable'
names "rules-prod-agent-block: prod-checker names what is BLOCK" "$PA" 'BLOCK'
names "rules-prod-agent-confirmed: CONFIRMED only for a path read line by line" "$PA" 'CONFIRMED only'
names "rules-prod-agent-where: the report has WHERE lines" "$PA" 'WHERE:'
names "rules-prod-agent-direction: the report has DIRECTION lines" "$PA" 'DIRECTION:'
names "rules-prod-agent-tools-used: the report ends with TOOLS USED" "$PA" 'TOOLS USED'
names "rules-prod-attack-bundle: /attack looks for a secret in the client bundle" "$RS/attack/catalogs.md" 'client bundle'
names "rules-prod-attack-bypass: /attack tries the backend bypassing the front" "$RS/attack/catalogs.md" 'bypassing the front'
names "rules-prod-attack-applies: the catalog says when the boundary items do not apply" "$RS/attack/catalogs.md" 'does not apply'
names "rules-prod-attack-skill: /attack names the client bundle in its minimum" "$RS/attack/SKILL.md" 'client bundle'
names "rules-prod-attacker-applies: a reasoned does-not-apply line counts as the attempt" "$TARGET/agents/attacker.md" 'does not apply'

echo "== uninstall: a trial target"
ut="$TMP/untrial"; uh="$TMP/unhome"; mkdir -p "$uh/bin"
for w in cc-night cc-fullrun cc-pertask cc-sessiontime cc-cleanup; do : > "$uh/bin/$w"; done
if CC_BACKUP_DIR="$TMP/untrial-backup" CC_SKIP_PLUGINS=1 "$SRC/install.sh" "$ut" >/dev/null 2>&1 && HOME="$uh" "$SRC/uninstall.sh" "$TMP/untrial-backup" "$ut" >/dev/null 2>&1; then
  left=$(ls "$uh/bin" | tr '\n' ' ')
  [ "$left" = "cc-cleanup cc-fullrun cc-night cc-pertask cc-sessiontime " ] && ok "uninstall-trial-keeps-home-bin: commands outside the target stay" || bad "uninstall-trial-keeps-home-bin: commands outside the target stay" "left in the home bin: ${left:-nothing}"
  gone=$(ls -d "$ut/bin/cc-night" "$ut/bin/cc-fullrun" "$ut/bin/cc-pertask" "$ut/bin/cc-sessiontime" "$ut/bin/cc-cleanup" "$ut/pertask" "$ut/sessiontime" "$ut/cleanup" 2>/dev/null | tr '\n' ' ')
  [ -z "$gone" ] && ok "uninstall-removes-commands: the target's commands and their packages are gone" || bad "uninstall-removes-commands: the target's commands and their packages are gone" "still there: $gone"
else bad "uninstall-trial: install and uninstall of a trial target" "one of them failed"; fi

echo "== install: retired keys"
ri="$TMP/retire"; mkdir -p "$ri/skills"
printf '{"modelSettings":{"claude-opus-5":{"maxEffortLevel":"high"},"claude-fable-5-1":{"maxEffortLevel":"medium"}}}' > "$ri/settings.json"
if CC_BACKUP_DIR="$TMP/retire-backup" CC_SKIP_PLUGINS=1 "$SRC/install.sh" "$ri" >/dev/null 2>&1; then
  if jq -e '(.modelSettings | has("claude-opus-5") | not) and .modelSettings["claude-fable-5-1"].maxEffortLevel == "medium"' "$ri/settings.json" >/dev/null 2>&1; then ok "install-retire: the old Opus 5 effort override goes, the owner's own entry stays"; else bad "install-retire: the old Opus 5 effort override goes, the owner's own entry stays" "$(jq -c .modelSettings "$ri/settings.json")"; fi
  printf '{"modelSettings":{"claude-opus-5":{"maxEffortLevel":"high"}}}' > "$ri/settings.json"
  CC_BACKUP_DIR="$TMP/retire-backup2" CC_SKIP_PLUGINS=1 "$SRC/install.sh" "$ri" >/dev/null 2>&1
  if jq -e 'has("modelSettings") | not' "$ri/settings.json" >/dev/null 2>&1; then ok "install-retire: an emptied modelSettings is removed"; else bad "install-retire: an emptied modelSettings is removed" "$(jq -c .modelSettings "$ri/settings.json")"; fi
  printf '{"modelSettings":{"claude-opus-5":{"effortLevel":"high","maxEffortLevel":"high"}}}' > "$ri/settings.json"
  CC_BACKUP_DIR="$TMP/retire-backup3" CC_SKIP_PLUGINS=1 "$SRC/install.sh" "$ri" >/dev/null 2>&1
  if jq -e '.modelSettings["claude-opus-5"] == {"effortLevel":"high"}' "$ri/settings.json" >/dev/null 2>&1; then ok "install-retire: the harness cap leaves a mixed Opus 5 entry, the effortLevel stays"; else bad "install-retire: the harness cap leaves a mixed Opus 5 entry, the effortLevel stays" "$(jq -c .modelSettings "$ri/settings.json")"; fi
  CC_BACKUP_DIR="$TMP/retire-backup4" CC_SKIP_PLUGINS=1 "$SRC/install.sh" "$ri" >/dev/null 2>&1
  tgn=$(jq -r '[.hooks.SubagentStart, .hooks.PreToolUse, .hooks.PostToolUse | [.[]?.hooks[]? | select(.command | test("turn-guard\\.sh$"))] | length] | map(tostring) | join(" ")' "$ri/settings.json" 2>/dev/null)
  if [ "$tgn" = "1 1 1" ]; then ok "install-rerun-no-dup: a second install leaves one turn-guard entry per event"; else bad "install-rerun-no-dup: a second install leaves one turn-guard entry per event" "SubagentStart PreToolUse PostToolUse: $tgn"; fi
else bad "install-retire: install.sh into a trial target" "install failed"; fi
echo "== agenttest"
if [ -x "$SRC/agenttest.sh" ]; then
  at=$(AGENTTEST_OUT="$TMP/agenttest" "$SRC/agenttest.sh" --self-check 2>&1)
  check "agenttest judge separates found, missed and decoy" "$at" 'agenttest self-check: ok'
else
  bad "agenttest.sh present" "missing or not executable"
fi

echo "== disabled hooks"
out=$(jq -n --arg f "$TMP/big.py" '{tool_name:"Read",tool_input:{file_path:$f}}' | CC_DISABLED_HOOKS=read-guard "$H/read-guard.sh"); check_empty "disabled-hooks: read-guard" "$out"
out=$(jq -n --arg c "cat $TMP/big.py" '{tool_name:"Bash",tool_input:{command:$c}}' | CC_DISABLED_HOOKS=x,bash-read-guard python3 "$H/bash-read-guard.py"); check_empty "disabled-hooks: bash-read-guard" "$out"
out=$(jq -n '{tool_name:"Bash",tool_input:{command:"git stash"},cwd:"/tmp"}' | CC_DISABLED_HOOKS=git-guard python3 "$H/git-guard.py"); check_empty "disabled-hooks: git-guard" "$out"
out=$(jq -n --arg c "$stallproj" '{cwd:$c,session_id:"disabled-case",last_assistant_message:"x"}' | CC_DISABLED_HOOKS=stop-guard HOME="$TMP" "$H/stop-guard.sh"); check_empty "disabled-hooks: stop-guard" "$out"
out=$(jq -n --arg f "$TMP/big.py" '{tool_name:"Read",tool_input:{file_path:$f}}' | CC_DISABLED_HOOKS=retry-guard "$H/read-guard.sh"); check "disabled-hooks: another hook's id does not disable this one" "$out" '"permissionDecision": *"deny"'
for src_hook in "$SRC"/hooks/*.sh "$SRC"/hooks/*.py; do
  f="$H/$(basename "$src_hook")"; [ -f "$f" ] || continue
  id=$(basename "$f"); id=${id%.*}
  case "$id" in agent-def|plan-pick) continue ;; esac
  grep -q 'CC_DISABLED_HOOKS' "$f" && ok "disabled-hooks: $id honours the switch" || bad "disabled-hooks: $id honours the switch" "no CC_DISABLED_HOOKS check in $f"
done

echo "== lint (the harness itself)"
pgq_files=("$H"/*.sh); [ "$TARGET" = "$SRC" ] && pgq_files+=("$SRC"/*.sh)
pgq=""
for f in "${pgq_files[@]}"; do
  [ -f "$f" ] && grep -q 'pipefail' "$f" || continue
  while IFS=: read -r n _; do pgq="$pgq ${f#"$TARGET"/}:$n"; done < <(grep -nE '\|[[:space:]]*grep([[:space:]]+-[A-Za-z]+)*[[:space:]]+(-[A-Za-z]*q|--quiet|--silent)' "$f")
done
if [ -z "$pgq" ]; then ok "no-pipe-grep-q: no pipe into grep -q in a pipefail script"; else bad "no-pipe-grep-q: no pipe into grep -q in a pipefail script" "${pgq# }"; fi
if command -v shellcheck >/dev/null; then
  sc=$(shellcheck -S warning "$H"/*.sh "$SRC"/*.sh 2>&1); [ -z "$sc" ] && ok "lint-shell: shellcheck, warnings and above" || bad "lint-shell: shellcheck, warnings and above" "$sc"
else echo "  SKIP  lint-shell: shellcheck not installed"; fi
if command -v ruff >/dev/null; then
  rf=$(ruff check --no-cache --extend-exclude "$SRC/selftest/agentcases" "$H" "$SRC/project-template" "$SRC/selftest" "$SRC/fullrun" "$SRC/pertask" "$SRC/sessiontime" "$SRC/cleanup" 2>&1); grep -q 'All checks passed' < <(printf '%s' "$rf") && ok "lint-python: ruff" || bad "lint-python: ruff" "$rf"
else echo "  SKIP  lint-python: ruff not installed"; fi
if command -v gitleaks >/dev/null && [ -d "$SRC/.git" ]; then
  gl=$(gitleaks git --no-banner --redact "$SRC" 2>&1); [ $? -eq 0 ] && ok "no-secrets: gitleaks over the history" || bad "no-secrets: gitleaks over the history" "$gl"
else echo "  SKIP  no-secrets: gitleaks not installed or not a git checkout"; fi

echo "== speaking outside the repository"
C="$TARGET/CLAUDE.md"; PT="$TARGET/project-template/docs/PROJECT.md"; IN="$TARGET/skills/intake/SKILL.md"
if grep -q '^## Speaking outside the repository' "$C"; then ok "the contract carries the outward-speech rule"; else bad "the contract carries the outward-speech rule" "section missing from CLAUDE.md"; fi
if grep -q 'you draft it, the user sends it' "$C"; then ok "the session never writes in the user's voice outside"; else bad "the session never writes in the user's voice outside" "rule missing"; fi
if grep -q 'never announce what made the change and you never deny it' "$C"; then ok "neither announce nor deny"; else bad "neither announce nor deny" "rule missing"; fi
if grep -q '^## 8\. Disclosure required by the receiving repository' "$PT"; then ok "PROJECT.md template has the disclosure row"; else bad "PROJECT.md template has the disclosure row" "section missing"; fi
if grep -q 'Contributing outward' "$IN"; then ok "/intake asks what the receiving repository requires"; else bad "/intake asks what the receiving repository requires" "question missing"; fi
if ! grep -q '1400' "$C" && grep -qi 'modul' "$C"; then ok "contract-modularity-rule: modular code instead of a line limit"; else bad "contract-modularity-rule: modular code instead of a line limit" "$(grep -n '1400\|odul' "$C")"; fi

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
