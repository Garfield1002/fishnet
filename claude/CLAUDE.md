## Compute cluster (managed)

This host belongs to a Slurm cluster (`cluster-status` shows nodes and free resources).

- Run heavy work (big builds, long tests, data processing, experiments, anything needing several CPUs or minutes) on compute nodes with `cluster-run` (short, synchronous) or `cluster-submit` (long, background); see the `cluster-compute` skill. Light work stays local.
- Only `/home`, `/projects`, `/shared` are visible on every node. Files in `/tmp` and `/scratch`, and local processes, are not. `cluster-run` jobs (not `cluster-submit`) do reach this host's Unix sockets (same path) and `localhost` ports. Put job inputs and helper scripts in `$CLUSTER_SESSION_DIR` or the project directory.
- A submitted job is not a successful job: check its exit code and logs (`cluster-job wait|status|logs`) before reporting results.
- Request only needed resources, never cancel other users' jobs, never bypass Slurm limits, and do not modify cluster infrastructure or run privileged commands without explicit approval.
