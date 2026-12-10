#!/usr/bin/env bash
# Job-level acceptance tests. Run as an ORDINARY user on any cluster node,
# from a directory on shared storage:
#
#   cd /shared/tmp && bash /path/to/tests/acceptance.sh [--desktop NODE] [--skip-slow]
#
# All workloads are tiny (seconds, <= 2 CPUs, <= 300 MB) and only use
# your own jobs. Tests 1-5 are infrastructure checks in playbooks/verify.yml.
# Prints PASS/FAIL/SKIP per test and exits non-zero if anything failed.
# ok/bad always return 0, and single-quoted $VARS are meant to expand remotely:
# shellcheck disable=SC2015,SC2016
set -uo pipefail

NODE=""            # explicit desktop for test 7 (default: first idle compute node)
BIG_NODE=""        # explicit node of another partition for test 6 (optional)
BIG_PARTITION=""   # partition for test 6 (e.g. bignode), skipped if empty
while [[ $# -gt 0 ]]; do
    case $1 in
        --desktop) NODE=$2; shift 2 ;;
        --big-partition) BIG_PARTITION=$2; shift 2 ;;
        --big-node) BIG_NODE=$2; shift 2 ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
done

pass=0 fail=0 skip=0
ok()   { echo "PASS  $1"; pass=$((pass + 1)); }
bad()  { echo "FAIL  $1${2:+ -- $2}"; fail=$((fail + 1)); }
skp()  { echo "SKIP  $1${2:+ -- $2}"; skip=$((skip + 1)); }
json() { python3 -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {}, {"d": d}))' "$1"; }

WORK=$(mktemp -d "${PWD}/acceptance.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 2

# Pick a responding compute node in the default partition.
if [[ -z $NODE ]]; then
    NODE=$(sinfo -h -N -o '%N %T %P' | awk '$3 ~ /\*$/ && $2 ~ /^(idle|mixed)$/ {print $1; exit}')
fi
[[ -n $NODE ]] || { echo "no idle node in the default partition"; exit 2; }
echo "# using node $NODE, work dir $WORK"

# 6. Explicit execution on another partition (e.g. a big server)
if [[ -n $BIG_PARTITION ]]; then
    out=$(cluster-run -p "$BIG_PARTITION" ${BIG_NODE:+-w "$BIG_NODE"} -- hostname 2>&1)
    [[ $? -eq 0 && ( -z $BIG_NODE || $out == "$BIG_NODE" ) ]] && ok "6 explicit partition $BIG_PARTITION ($out)" || bad "6 explicit partition" "$out"
else
    skp "6 explicit big-node partition" "no --big-partition (no compute node outside desktops)"
fi

# 7. Explicit execution on a desktop
out=$(cluster-run -w "$NODE" -- hostname 2>&1)
[[ $out == "$NODE" ]] && ok "7 explicit node ($out)" || bad "7 explicit node" "$out"

# 8. Automatic node selection (default partition and 'all')
out=$(cluster-run -- hostname 2>&1) && ok "8a automatic node, default partition ($out)" || bad "8a automatic node" "$out"
out=$(cluster-run -p all -- hostname 2>&1) && ok "8b automatic node, partition all ($out)" || bad "8b partition all" "$out"

# 9. CPU allocation enforcement: the task may only see/use its allocation.
out=$(cluster-run --cpus 2 -- sh -c 'echo "$(nproc) $OMP_NUM_THREADS"' 2>&1)
read -r nproc omp <<<"$out"
total=$(sinfo -h -N -n "$NODE" -o %c | head -1)
if [[ $omp == 2 && $nproc -lt $total ]]; then
    ok "9 CPU enforcement (nproc=$nproc of $total, OMP_NUM_THREADS=$omp)"
elif [[ $omp == 2 ]]; then
    skp "9 CPU enforcement" "nproc=$nproc of $total: cpuset not constrained (ConstrainCores=no?)"
else
    bad "9 CPU enforcement" "$out"
fi

# 10. Memory enforcement: 100M job allocating 300M must be killed by its cgroup.
cat >"$WORK/eat.py" <<'EOF'
import time
blocks = []
for i in range(30):
    blocks.append(bytearray(10 * 1024 * 1024))  # touch 10 MB at a time
    time.sleep(0.02)
print("allocated 300MB")
EOF
out=$(cluster-run --mem 100M --time 2:00 -- python3 "$WORK/eat.py" 2>&1); rc=$?
if [[ $rc -ne 0 && $out != *"allocated 300MB"* ]]; then
    ok "10 memory enforcement (rc=$rc)"
else
    bad "10 memory enforcement" "rc=$rc out=$out"
fi
out=$(cluster-run --mem 400M --time 2:00 -- python3 "$WORK/eat.py" 2>&1)
[[ $out == *"allocated 300MB"* ]] && ok "10b within-limit allocation succeeds" || bad "10b" "$out"

# 11 + 12. Background job, monitoring, exit codes
j=$(cluster-submit --time 2:00 -- sh -c 'echo to-stdout; echo to-stderr >&2; exit 3')
id=$(json 'd["job_id"]' <<<"$j")
w=$(cluster-job wait "$id" --timeout 300); rc=$?
st=$(json 'd["state"]' <<<"$w")
if [[ $rc -eq 3 && $st == FAILED && $(cluster-job logs "$id") == to-stdout && $(cluster-job logs --err "$id") == to-stderr ]]; then
    ok "11/12a batch job, logs and exit code 3 (job $id)"
else
    bad "11/12a batch job" "rc=$rc state=$st $w"
fi
j=$(cluster-submit --time 5:00 -- sleep 300); id=$(json 'd["job_id"]' <<<"$j")
sleep 3
c=$(cluster-job cancel "$id" 2>&1)
w=$(cluster-job wait "$id" --timeout 120); st=$(json 'd["state"]' <<<"$w")
[[ $st == CANCELLED* ]] && ok "12b cancellation (job $id: $st)" || bad "12b cancellation" "$c / $w"
out=$(cluster-run -- sh -c 'exit 7' 2>&1); rc=$?
[[ $rc -eq 7 ]] && ok "12c cluster-run propagates exit code 7" || bad "12c" "rc=$rc $out"

# 13. Job arrays
j=$(cluster-submit --array 0-3 --time 2:00 -- sh -c 'echo "task $SLURM_ARRAY_TASK_ID"')
id=$(json 'd["job_id"]' <<<"$j")
w=$(cluster-job wait "$id" --timeout 300); rc=$?
n=$(json 'len([t for t in d["tasks"] if t["state"] == "COMPLETED"])' <<<"$w")
logs=$(cluster-job logs "$id" | grep -c '^task [0-3]$')
[[ $rc -eq 0 && $n -eq 4 && $logs -eq 4 ]] && ok "13 job array (4 tasks, job $id)" || bad "13 job array" "rc=$rc completed=$n logs=$logs"

# 14. Temporary script on shared storage executed remotely
printf '#!/bin/sh\necho "helper ran on $(hostname) in $(pwd)"\n' >"$WORK/helper.sh"; chmod +x "$WORK/helper.sh"
out=$(cluster-run -w "$NODE" -- "$WORK/helper.sh" 2>&1)
[[ $out == "helper ran on $NODE in $WORK" ]] && ok "14 shared temporary script" || bad "14 shared script" "$out"
out=$(cluster-run -- /tmp/nonexistent.sh 2>&1); rc=$?
[[ $rc -eq 125 && $out == *node-local* ]] && ok "14b node-local path refused" || bad "14b node-local path" "rc=$rc $out"

# 15. Arguments with spaces and shell metacharacters survive unchanged
args=('a b' '$HOME' '`id`' '"q"' "it's" ';' '|' '*' '$(echo pwned)' '' 'tab	x' 'ünï')
expect=$(printf '<%s>\n' "${args[@]}")
out=$(cluster-run -- printf '<%s>\n' "${args[@]}" 2>&1)
[[ $out == "$expect" ]] && ok "15a cluster-run argument quoting" || bad "15a quoting" "$out"
j=$(cluster-submit --time 2:00 -- printf '<%s>\n' "${args[@]}"); id=$(json 'd["job_id"]' <<<"$j")
cluster-job wait "$id" --timeout 300 >/dev/null
out=$(cluster-job logs "$id")
[[ $out == "$expect" ]] && ok "15b cluster-submit argument quoting" || bad "15b quoting" "$out"

# Secrets are not exported implicitly
out=$(FAKE_API_TOKEN=s3cret cluster-run -- sh -c 'echo "${FAKE_API_TOKEN:-unset}"' 2>&1)
[[ $out == unset ]] && ok "15c credentials not exported" || bad "15c credentials exported" "$out"

# Per-job private TMPDIR on node-local scratch
out=$(cluster-run -- sh -c 'echo "$TMPDIR"' 2>&1)
[[ $out == /scratch/job/* ]] && ok "15d per-job TMPDIR ($out)" || bad "15d TMPDIR" "$out"

# The shared /home at the controller's path during a job, even on a node
# that mounts it at /fishnet/home (prolog link); the link goes with the job.
me=$(id -un)
out=$(cluster-run -w "$NODE" -C "/home/$me" -- sh -c 'pwd; test -w "$HOME" && echo writable' 2>&1)
[[ $out == "/home/$me"$'\n'writable ]] && ok "15e /home/$me in jobs on $NODE" || bad "15e /home in jobs" "$out"
if [[ $(hostname -s) == "$NODE" ]] && findmnt -n /fishnet/home >/dev/null; then
    for _ in $(seq 20); do [[ -L /home/$me ]] || break; sleep 0.5; done
    [[ ! -L /home/$me ]] && ok "15f /home/$me link removed after the job" || bad "15f link left" "$(ls -l "/home/$me")"
fi

# 15g. Local sockets of the submit host work in the job at the same path
sock="$WORK/echo.sock"
python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(5)
while True:
    c,_=s.accept(); c.sendall(b"submit host: "+c.recv(100)); c.close()' "$sock" &
srv=$!
for _ in $(seq 20); do [[ -S $sock ]] && break; sleep 0.1; done
out=$(cluster-run -w "$NODE" -- python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(b"ping"); print(s.recv(100).decode())' "$sock" 2>&1)
kill "$srv" 2>/dev/null
[[ $out == "submit host: ping" ]] && ok "15g local socket forwarded into the job" || bad "15g socket forwarding" "$out"

# 16. Unavailable node: clear error instead of hanging
out=$(timeout 60 cluster-run -p no-such-partition -- true 2>&1); rc=$?
[[ $rc -eq 125 ]] && ok "16a missing partition -> error 125" || bad "16a" "rc=$rc $out"
out=$(timeout 60 cluster-run -w no-such-node -- true 2>&1); rc=$?
[[ $rc -ne 0 && $rc -ne 124 ]] && ok "16b unknown node -> error (rc=$rc)" || bad "16b" "rc=$rc $out"

echo "# passed=$pass failed=$fail skipped=$skip"
[[ $fail -eq 0 ]]
