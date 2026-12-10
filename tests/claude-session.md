# Claude Code tests (acceptance tests 19 and 20)

Manual, because they start a real (billed) Claude Code session. Run as an
ordinary user on a desktop, from a scratch directory on shared storage.

## 19. Skill discovery

```sh
ls /etc/claude-code/.claude/skills/cluster-compute/SKILL.md
claude plugin validate /etc/claude-code/.claude/skills      # "Validation passed"
mkdir -p /shared/tmp/$USER/skilltest && cd /shared/tmp/$USER/skilltest
cluster-claude -p "List the skills available to you whose name starts with cluster. Answer with the names only."
```

Pass: the answer contains `cluster-compute`.

## 20. A session submits a workload remotely

```sh
cd /shared/tmp/$USER/skilltest
cluster-claude -p --allowedTools "Bash(cluster-*:*) Bash(cat:*) Write" \
  "Compute the sum of the first 50 million integers with a short Python script. \
   Treat it as CPU-heavy work. Report the job id, the node it ran on, the exit code and the result."
```

Pass:

* the answer names a job id and a compute node (not the local host);
* `cluster-job status <id>` shows `COMPLETED`, exit code 0;
* the helper script was written under `$CLUSTER_SESSION_DIR` or the current
  directory (both shared), not `/tmp`;
* after the session ends, `/shared/tmp/$USER/claude-*` for that session is gone
  (or kept with a message if a job still referenced it).

Also check temp placement while a session runs:
`ls /shared/tmp/$USER/claude-*/claude-$(id -u)/` (Claude Code's own temp files).
