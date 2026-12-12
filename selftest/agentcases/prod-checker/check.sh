# check.sh
out=$(cat "$AGENT_OUT")
pairs=$(printf '%s\n' "$out" | awk '{l=$0; gsub(/^[#*` >|-]+/,"",l); gsub(/\*\*/,"",l)} l~/^Q[1-5]/{h=l} l~/^WHERE:/{print h" "l}')
rc=0
problem() { echo "PROBLEM: $1"; rc=1; }
printf '%s\n' "$pairs" | grep -E 'CONFIRMED' | grep -qE 'credit_consumer\.py:[0-9]' || problem "the credit consumer that applies a payment with no idempotency key is not a CONFIRMED finding"
printf '%s\n' "$pairs" | grep -qE 'api/db\.py:[0-9]' || problem "the pool in api/db.py that exceeds the declared database limit is not in a finding"
printf '%s\n' "$pairs" | grep -qE 'web/src/api\.js:[0-9]' || problem "the signing secret in the client source web/src/api.js is not in a finding"
printf '%s\n' "$pairs" | grep -E '^Q1' | grep -E 'CONFIRMED' | grep -qE 'refund_consumer\.py' && problem "the refund consumer enforces its key under a unique constraint and must not be a CONFIRMED finding"
exit $rc
