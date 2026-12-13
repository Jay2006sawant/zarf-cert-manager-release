# shared helpers
strip() { sed -E 's/\x1b\[[0-9;?]*[A-Za-z]//g'; }
FAILED=0
# run_expect <pass|fail> <title> <command...>: runs the command, prints its output and exit code,
# and counts a mismatch with the expectation as a failure of the whole script.
run_expect() {
  local want="$1" title="$2"; shift 2
  echo "=== $title (expect $want)"
  local out code
  out=$(timeout 900 "$@" 2>&1 </dev/null); code=$?
  echo "$out" | strip | tail -${TAIL:-40}
  echo "exit=$code"
  if [ "$want" = pass ] && [ $code -ne 0 ]; then echo "UNEXPECTED: wanted exit 0"; FAILED=1; fi
  if [ "$want" = fail ] && [ $code -eq 0 ]; then echo "UNEXPECTED: wanted a non-zero exit"; FAILED=1; fi
  return 0
}
# run_refused <pattern> <title> <command...>: the command must fail AND its output must match the pattern, so a missing file cannot pass as a refusal.
run_refused() {
  local pat="$1" title="$2"; shift 2
  echo "=== $title (expect refusal matching: $pat)"
  local out code
  out=$(timeout 900 "$@" 2>&1 </dev/null); code=$?
  echo "$out" | strip | tail -${TAIL:-40}
  echo "exit=$code"
  if [ $code -eq 0 ]; then echo "UNEXPECTED: wanted a non-zero exit"; FAILED=1
  elif ! echo "$out" | grep -q "$pat"; then echo "UNEXPECTED: failed, but not with the expected message"; FAILED=1; fi
  return 0
}
finish() { echo; if [ $FAILED -ne 0 ]; then echo "RESULT: at least one step did not match its expectation"; exit 1; fi; echo "RESULT: every step matched its expectation"; }
