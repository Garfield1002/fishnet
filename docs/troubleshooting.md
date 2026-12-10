# Troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| `cluster-*`: "cannot reach the Slurm controller" | `systemctl status slurmctld` on controller; `scontrol ping` | start slurmctld; firewall on controller must accept 6817 from nodes |
| Node `down*` / `not_responding` | `systemctl status slurmd` on node; `/var/log/slurm/slurmd.log` | start slurmd; `scontrol update nodename=X state=resume` |
| Node `drained`, reason "Low RealMemory" | `slurmd -C` vs `scontrol show node X` | `make deploy` (re-reads hardware), then resume |
| `Invalid authentication credential` / `Protocol authentication error` | `munge -n \| ssh node unmunge` | same key everywhere (`make deploy`), clocks in sync (`timedatectl`) |
| srun hangs at "job N queued and waiting for resources" | `cluster-status`, `squeue -j N -o %R` | request less CPU/memory, or another partition |
| srun: "Unable to contact step" / hangs after allocation | firewall on the *submit* host blocks 60001-63000 | allow `SrunPortRange` from compute nodes |
| `cluster-run`: "not on shared storage" | `pwd` | run from `/home`, `/projects`, `/shared` |
| "Out Of Memory" (cluster-run exit 1) / batch exit 137, state `OUT_OF_MEMORY` | `cluster-job status ID` | raise `--mem` |
| Job state `TIMEOUT` | | raise `--time` (max: partition MaxTime) |
| `/fishnet/home` (or `/home/<user>` in a job) hangs on a node | `systemctl status nfs-server` on reef; `ping` | NFS is `hard`: processes resume when the server returns |
| Permission denied on NFS files | `id` on both hosts | UID/GID must match (SSSD on both); root is squashed by design |
| `add-node` stops: "/fishnet/home ... is not empty" | `ls -A /fishnet/home` on the node | move that data away (docs/adding-nodes.md) |
| Job on a desktop: `/home/<user>` missing or is the desktop's own dir | `ls -l /home/<user>`; `journalctl -t cluster-prolog` | the prolog links it to `/fishnet/home/<user>` only if no local entry of that name exists |
| `cluster-claude`: session dir kept | message lists job ids | `cluster-claude --cleanup` after the jobs finish |

Useful commands (controller, as root): `sinfo -R` (reasons), `scontrol show
node X`, `scontrol show job N`, `journalctl -u slurmctld`, `exportfs -v`,
`nft list table inet cluster_fw`.

## Rollback

Every templated configuration file is backed up next to the original
(`<file>.<timestamp>~`) when Ansible changes it.

* **Undo the last configuration change**: restore the backup
  (`ls /etc/slurm/*~`), then `systemctl restart slurmctld` / `slurmd`; or
  `git revert` the change in this repository and `make deploy`.
* **Remove the cluster from a node** (as root, data is untouched):

  ```sh
  systemctl disable --now slurmd slurmctld cluster-firewall munge 2>/dev/null
  apt-get remove slurmd slurmctld slurm-client       # keeps /var/lib/slurm
  # compute nodes: unmount shared storage
  umount /fishnet/home /projects /shared && sed -i.bak '\#:/home\|:/projects\|:/shared#d' /etc/fstab
  find /home -maxdepth 1 -type l -lname '/fishnet/home/*' -delete
  rm -f /etc/systemd/system/user.slice.d/50-cluster.conf && systemctl daemon-reload
  # controller: remove cluster exports (other exports unaffected)
  rm /etc/exports.d/cluster.exports && exportfs -ra
  # hosts block / managed CLAUDE.md block: delete the lines between the
  # "BEGIN/END compute-cluster" markers in /etc/hosts and /etc/claude-code/CLAUDE.md
  rm -rf /etc/claude-code/.claude/skills/cluster-compute /usr/local/bin/cluster* /etc/cluster
  ```

  Directories created on the controller (`/projects`, `/shared`) are kept
  with their data.
