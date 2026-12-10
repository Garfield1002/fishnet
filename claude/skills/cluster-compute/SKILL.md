---
name: cluster-compute
description: Run computationally expensive work on the Slurm compute cluster instead of locally. Use this whenever a command is CPU- or memory-heavy or long-running - builds/compilations, long or parallel test suites, data processing, simulations, scientific experiments, parameter sweeps, model training/evaluation, benchmarks - or when the user mentions the cluster, Slurm, nodes, desktops or jobs.
---

# Cluster compute

This machine is part of a Slurm cluster. Heavy work goes to compute nodes; light work (reading/editing files, git, small scripts, quick checks under ~1 minute and ~1 CPU) stays local.

## Tools (wrappers around srun/sbatch; all support --help)

- `cluster-status [--json]` - nodes, free CPUs/memory, your jobs.
- `cluster-run [opts] -- CMD ARGS...` - synchronous (srun). Same stdout/stderr/exit code as CMD. Exit 125 = request refused or rejected by Slurm before CMD ran (message on stderr), not CMD.
- `cluster-submit [opts] -- CMD ARGS...` - background batch job (sbatch). Prints JSON: `job_id`, `stdout`, `stderr`, `exit_file`.
- `cluster-job status|wait|logs|cancel|list JOBID` - `wait` exits with the job's exit code; `logs --err`, `logs -n 50`.
- Options: `--cpus N --mem 8G --time HH:MM:SS -p PARTITION -w NODE --array 0-9 --env NAME`.
- Plain `srun`/`sbatch`/`squeue`/`scancel` also work.

## Before submitting

1. Estimate CPUs, memory and runtime. Request only what is needed; defaults are 1 CPU, 2G, 1h (run) / 4h (submit).
2. `cluster-status` if capacity matters. The default partition `desktops` suits most jobs; `all` spans every compute node. Use a specific node/partition only if needed or asked.
3. Match thread counts to `--cpus` (`make -j N`, `pytest -n N`, `OMP_NUM_THREADS` is set for you).
4. < ~10 min and you need the output now: `cluster-run`. Longer: `cluster-submit`, then `cluster-job wait JOBID --timeout ...` or check back later.
5. Many independent runs: one `cluster-submit --array 0-N` using `$SLURM_ARRAY_TASK_ID`, not N submissions.

## Files: what is visible on compute nodes

- Shared (same path on every node): `/home`, `/projects`, `/shared`. Run from a directory there.
- Node-local (NOT visible to jobs): files in `/tmp`, `/scratch`, `$TMPDIR` of this session (node-local), processes, the Claude sandbox.
- Forwarded into `cluster-run` jobs (not `cluster-submit`): your listening Unix sockets (same path; ssh-agent, tmux, ...) and your `localhost` TCP ports; ports a job opens on its `localhost` appear on this host. Decided at job start; `-v` lists what was not forwarded, `--isolated` turns it off.
- Helper scripts/inputs for a job: write them under `$CLUSTER_SESSION_DIR` (shared, private to you, removed when the session ends unless a job still uses it) or the project directory. Never under /tmp.
- Inside a job, `$TMPDIR` is private node-local scratch (deleted at job end): use it for heavy temporary I/O and copy results back to shared storage.
- Concurrent agents: use separate working directories or git worktrees and distinct output paths.
- API keys and tokens are not exported into jobs; pass a variable only with `--env NAME` when the user wants it.

## Reporting

- Submission is not success. Before reporting, get the final state and exit code (`cluster-job wait/status`) and read the logs (`cluster-job logs JOBID`, `--err`).
- Poll gently: `cluster-job wait` backs off by itself; otherwise check no more than every ~30-60 s.
- On failure, read stderr, diagnose, and fix the cause. Retry at most once or twice; don't loop.
- Out of memory ("Out Of Memory" from srun, state OUT_OF_MEMORY, exit 137 in batch jobs) or time limit (TIMEOUT): say so and propose a larger request; do not silently escalate resources.

## Rules

- Do not bypass Slurm (no ssh to nodes to run work, no heavy work locally to avoid queueing).
- Only cancel your own jobs. Do not change cluster configuration or run privileged commands (sudo, scontrol update) unless the user explicitly asks.
- Do not disable Claude Code permissions or the sandbox. If the sandbox blocks Slurm commands, ask the user.
