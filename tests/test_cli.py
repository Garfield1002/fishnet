#!/usr/bin/env python3
"""Offline tests for scripts/cluster (no Slurm needed).

Fake srun/sbatch/sinfo/squeue/scontrol on PATH record their argv as JSON, so
quoting, option building, environment filtering and the generated batch
script can be checked. Run: python3 -m unittest tests/test_cli.py
"""

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CLI = os.path.join(ROOT, "scripts", "cluster")

FAKE = textwrap.dedent("""\
    #!/usr/bin/env python3
    import json, os, sys
    name = os.path.basename(sys.argv[0])
    with open(os.environ["FAKE_LOG"], "a") as f:
        f.write(json.dumps([name] + sys.argv[1:]) + "\\n")
    if name == "sinfo":
        print("desktops* idle")
        print("all idle")
        if "-N" in sys.argv: print("node1 idle")
    elif name == "sbatch" and "--test-only" in sys.argv:
        if os.environ.get("FAKE_REJECT"):
            sys.exit("sbatch: error: Memory specification can not be satisfied")
        print("sbatch: Job 4243 to start at now", file=sys.stderr)
    elif name == "sbatch":
        print("4242")
    elif name in ("squeue", "scontrol"):
        down = os.environ.get("FAKE_DOWN")  # file holding how many calls fail
        if down and os.path.exists(down):
            n = int(open(down).read())
            if n > 0:
                open(down, "w").write(str(n - 1))
                sys.exit("slurm_load_jobs error: Unable to contact slurm controller")
        out = os.environ.get("FAKE_" + name.upper())  # file with canned output
        if out and os.path.exists(out):
            sys.stdout.write(open(out).read())
    elif name == "srun":
        # behave like srun: run the command locally with the requested env only
        args = sys.argv[1:]
        while args and args[0].startswith("--"):
            args.pop(0)
        os.execvp(args[0], args)
""")


class CliTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.bin = os.path.join(self.tmp, "bin")
        os.mkdir(self.bin)
        for name in ("srun", "sbatch", "sinfo", "squeue", "scontrol", "scancel"):
            path = os.path.join(self.bin, name)
            with open(path, "w") as f:
                f.write(FAKE)
            os.chmod(path, 0o755)
        for name in ("run", "submit", "status", "job", "claude"):
            os.symlink(CLI, os.path.join(self.bin, f"cluster-{name}"))
        self.shared = os.path.join(self.tmp, "shared")
        os.makedirs(os.path.join(self.shared, "logs"))
        self.conf = os.path.join(self.tmp, "cluster.conf")
        with open(self.conf, "w") as f:
            f.write(f'CLUSTER_SHARED_PATHS="{self.shared}"\n'
                    f"CLUSTER_LOG_DIR={self.shared}/logs\n"
                    f"CLUSTER_SESSION_ROOT={self.shared}/tmp\n"
                    "CLUSTER_FORWARD=0\n")   # forwarding has its own tests (ForwardTest)
        self.log = os.path.join(self.tmp, "calls.jsonl")
        import pwd
        self.user = pwd.getpwuid(os.getuid()).pw_name
        self.env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": self.tmp, "USER": "tester",
                    "CLUSTER_CONF": self.conf, "FAKE_LOG": self.log,
                    "ANTHROPIC_API_KEY": "sk-secret", "MY_TOKEN": "t"}

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_cli(self, *args, cwd=None):
        return subprocess.run([os.path.join(self.bin, args[0])] + list(args[1:]),
                              cwd=cwd or self.shared, env=self.env, capture_output=True, text=True)

    def calls(self, name):
        if not os.path.exists(self.log):
            return []
        with open(self.log) as f:
            return [c for c in map(json.loads, f) if c[0] == name]

    TRICKY = ["a b", "$HOME", "`id`", '"q"', "it's", ";", "|", "*", "$(echo x)", "", "t\tx", "ünï", "-n"]

    def test_run_preserves_arguments_and_exit_code(self):
        r = self.run_cli("cluster-run", "--cpus", "3", "--mem", "1G", "--",
                         "printf", "<%s>\n", *self.TRICKY)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, "".join(f"<{a}>\n" for a in self.TRICKY))
        srun = self.calls("srun")[0]
        self.assertIn("--cpus-per-task=3", srun)
        self.assertIn("--mem=1G", srun)
        self.assertIn(f"--chdir={os.path.realpath(self.shared)}", srun)
        r = self.run_cli("cluster-run", "--", "sh", "-c", "exit 7")
        self.assertEqual(r.returncode, 7)

    def test_run_maps_mounted_shared_path(self):
        # A desktop mounts the controller's shared dir elsewhere: jobs get the controller path.
        mount = os.path.join(self.tmp, "fishnet-home")
        os.makedirs(os.path.join(mount, "u", "proj"))
        with open(self.conf, "a") as f:
            f.write(f'CLUSTER_SHARED_MOUNTS="{mount}={self.shared}"\n')
        r = self.run_cli("cluster-run", "--", "true", cwd=os.path.join(mount, "u", "proj"))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"--chdir={self.shared}/u/proj", self.calls("srun")[0])

    def test_run_env_is_filtered(self):
        self.run_cli("cluster-run", "--cpus", "2", "--", "true")
        export = [a for a in self.calls("srun")[0] if a.startswith("--export=")][0]
        self.assertIn("PATH", export)
        self.assertIn("OMP_NUM_THREADS=2", export)
        self.assertNotIn("ANTHROPIC", export)
        self.assertNotIn("MY_TOKEN", export)
        r = self.run_cli("cluster-run", "--env", "MY_TOKEN", "--", "true")
        self.assertIn("looks like a credential", r.stderr)
        r = self.run_cli("cluster-run", "--env", "X=a,b", "--", "true")
        self.assertEqual(r.returncode, 125)

    def test_run_refuses_unshared_cwd_and_local_paths(self):
        r = self.run_cli("cluster-run", "--", "true", cwd=self.bin)
        self.assertEqual(r.returncode, 125)
        self.assertIn("not on shared storage", r.stderr)
        r = self.run_cli("cluster-run", "--", "python3", "/tmp/x.py")
        self.assertEqual(r.returncode, 125)
        self.assertIn("node-local", r.stderr)
        r = self.run_cli("cluster-run", "--", "prog", "--out=/scratch/o")
        self.assertEqual(r.returncode, 125)
        r = self.run_cli("cluster-run", "--allow-local-paths", "--dry-run", "--", "prog", "/tmp/x")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.calls("srun"), [])

    def test_run_validation(self):
        self.assertEqual(self.run_cli("cluster-run", "--mem", "lots", "--", "true").returncode, 125)
        self.assertEqual(self.run_cli("cluster-run", "--cpus", "0", "--", "true").returncode, 125)
        self.assertNotEqual(self.run_cli("cluster-run").returncode, 0)

    def test_submit_script_quoting_and_exit_file(self):
        r = self.run_cli("cluster-submit", "--cpus", "2", "--time", "00:10:00", "--",
                         "printf", "<%s>\n", *self.TRICKY)
        self.assertEqual(r.returncode, 0, r.stderr)
        out = json.loads(r.stdout)
        self.assertEqual(out["job_id"], "4242")
        sbatch = self.calls("sbatch")[0]
        self.assertIn("--parsable", sbatch)
        self.assertTrue(any(a.endswith("/%j.out") for a in sbatch))
        script = sbatch[-1]
        self.assertEqual(stat.S_IMODE(os.stat(script).st_mode), 0o700)
        # Execute the generated script as Slurm would.
        env = dict(self.env, SLURM_JOB_ID="4242")
        p = subprocess.run(["bash", script], env=env, capture_output=True, text=True)
        self.assertEqual(p.stdout, "".join(f"<{a}>\n" for a in self.TRICKY))
        with open(out["exit_file"]) as f:
            self.assertEqual(f.read().strip(), "0")

    def test_submit_array_and_failure_exit(self):
        r = self.run_cli("cluster-submit", "--array", "0-3", "--", "sh", "-c", "exit 4")
        out = json.loads(r.stdout)
        sbatch = self.calls("sbatch")[0]
        self.assertIn("--array=0-3", sbatch)
        self.assertTrue(any(a.endswith("/%A_%a.err") for a in sbatch))
        env = dict(self.env, SLURM_JOB_ID="4243", SLURM_ARRAY_JOB_ID="4242", SLURM_ARRAY_TASK_ID="2")
        p = subprocess.run(["bash", sbatch[-1]], env=env)
        self.assertEqual(p.returncode, 4)
        logs = os.path.dirname(out["exit_file"])
        with open(os.path.join(logs, "4242_2.exit")) as f:
            self.assertEqual(f.read().strip(), "4")
        # status falls back to exit files once Slurm forgot the job
        r = self.run_cli("cluster-job", "status", "4242")
        st = json.loads(r.stdout)
        self.assertEqual(st["state"], "FAILED")
        self.assertEqual(st["exit_code"], 4)

    def test_parsable(self):
        r = self.run_cli("cluster-submit", "--parsable", "--", "true")
        self.assertEqual(r.stdout.strip(), "4242")

    def test_job_rejects_bad_ids(self):
        r = self.run_cli("cluster-job", "status", "1; rm -rf /")
        self.assertEqual(r.returncode, 125)

    def test_claude_refuses_missing_binary(self):
        r = self.run_cli("cluster-claude", "--version")
        self.assertEqual(r.returncode, 125)
        self.assertIn("not installed", r.stderr)


    # ---- hardening (adversarial review)

    def test_submit_refuses_foreign_or_symlinked_log_dir(self):
        elsewhere = os.path.join(self.tmp, "attacker")
        os.mkdir(elsewhere)
        os.chmod(elsewhere, 0o777)
        os.symlink(elsewhere, os.path.join(self.shared, "logs", self.user))
        r = self.run_cli("cluster-submit", "--", "true")
        self.assertEqual(r.returncode, 125)
        self.assertIn("not a directory owned by you", r.stderr)
        self.assertEqual(self.calls("sbatch"), [])
        self.assertEqual(os.listdir(elsewhere), [])

    def test_mem_zero_refused(self):
        r = self.run_cli("cluster-run", "--mem", "0", "--", "true")
        self.assertEqual(r.returncode, 125)
        self.assertIn("0 is not allowed", r.stderr)

    def test_run_rejected_request_exits_125(self):
        self.env["FAKE_REJECT"] = "1"
        r = self.run_cli("cluster-run", "--mem", "999G", "--", "true")
        self.assertEqual(r.returncode, 125)
        self.assertIn("Memory specification", r.stderr)
        self.assertEqual(self.calls("srun"), [])
        test_only = self.calls("sbatch")[0]
        self.assertIn("--test-only", test_only)
        self.assertIn("--mem=999G", test_only)

    def test_low_free_space_refuses_new_jobs(self):
        with open(self.conf, "a") as f:
            f.write("CLUSTER_MIN_FREE_GB=1000000000\n")
        r = self.run_cli("cluster-submit", "--", "true")
        self.assertEqual(r.returncode, 125)
        self.assertIn("GB free", r.stderr)
        r = self.run_cli("cluster-run", "--", "true")
        self.assertEqual(r.returncode, 125)

    def test_status_and_wait_survive_unreachable_controller(self):
        down = os.path.join(self.tmp, "down")
        with open(down, "w") as f:
            f.write("2")  # squeue + scontrol of the first poll fail
        scontrol = os.path.join(self.tmp, "scontrol.out")
        with open(scontrol, "w") as f:
            f.write("JobId=4242 JobState=FAILED ExitCode=3:0 UserId=tester(1)\n")
        self.env.update(FAKE_DOWN=down, FAKE_SCONTROL=scontrol)
        r = self.run_cli("cluster-job", "wait", "4242", "--interval", "5")
        self.assertIn("still waiting", r.stderr)
        self.assertEqual(r.returncode, 3, r.stdout + r.stderr)
        self.assertEqual(json.loads(r.stdout)["state"], "FAILED")
        with open(down, "w") as f:
            f.write("2")
        r = self.run_cli("cluster-job", "status", "4242")
        self.assertEqual(r.returncode, 125)
        self.assertEqual(json.loads(r.stdout)["state"], "UNREACHABLE")

    def test_unknown_job_is_not_unreachable(self):
        r = self.run_cli("cluster-job", "status", "999")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["state"], "UNKNOWN")

    def test_claude_session_kept_for_batch_job_and_tmpdir_untouched(self):
        squeue = os.path.join(self.tmp, "squeue.out")
        envdump = os.path.join(self.tmp, "env.json")
        claude = os.path.join(self.bin, "claude")
        with open(claude, "w") as f:
            f.write(textwrap.dedent(f"""\
                #!/usr/bin/env python3
                import json, os, subprocess
                json.dump(dict(os.environ), open({envdump!r}, "w"))
                s = os.environ["CLUSTER_SESSION_DIR"]
                subprocess.run(["cluster-submit", "--allow-local-paths", "--", "python3", s + "/x.py"], check=True,
                               stdout=subprocess.DEVNULL)
                sb = [l for l in open(os.environ["FAKE_LOG"]) if l.startswith('["sbatch"')][-1]
                comment = [a for a in json.loads(sb) if a.startswith("--comment=")][0][10:]
                # (--allow-local-paths: the test tree lives under /tmp)
                # what squeue shows for a batch job: workdir, generated script, comment
                open({squeue!r}, "w").write("4242|/projects/p|/shared/logs/u/scripts/j.sh|" + comment + "\\n")
                """))
        os.chmod(claude, 0o755)
        self.env.update(FAKE_SQUEUE=squeue, TMPDIR="/tmp")
        r = self.run_cli("cluster-claude", "-p", "hi")
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(envdump) as f:
            env = json.load(f)
        session = env["CLUSTER_SESSION_DIR"]
        self.assertEqual(env["TMPDIR"], "/tmp")
        self.assertTrue(os.path.isdir(session), "session removed while a job uses it")
        self.assertIn("still used by job(s) 4242", r.stderr)
        os.remove(squeue)
        # A recent heartbeat means a session may still run on another node.
        r = self.run_cli("cluster-claude", "--cleanup", "0")
        self.assertTrue(os.path.isdir(session))
        old = os.path.getmtime(session) - 7200
        for p in (session, os.path.join(session, ".owner")):
            os.utime(p, (old, old))
        r = self.run_cli("cluster-claude", "--cleanup", "0")
        self.assertFalse(os.path.isdir(session), r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()


def load_cli():
    import importlib.machinery
    import importlib.util
    loader = importlib.machinery.SourceFileLoader("cluster_cli", CLI)
    spec = importlib.util.spec_from_loader("cluster_cli", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class ForwardTest(unittest.TestCase):
    """Pieces of cluster-run's forwarding that need no Slurm or namespaces."""

    @classmethod
    def setUpClass(cls):
        cls.cli = load_cli()

    def test_tcp_listeners_parse_proc(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        hdr = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
        with open(os.path.join(d, "tcp"), "w") as f:
            f.write(hdr)
            f.write("   0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000 0 1\n")  # 127.0.0.1:8080
            f.write("   1: 00000000:1CE9 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000 0 2\n")  # 0.0.0.0:7401
            f.write("   2: 0401 A8C0:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000 0 3\n".replace("0401 A8C0", "0401A8C0"))  # 192.168.1.4:22
            f.write("   3: 0100007F:0050 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0 0 4\n")  # root's
            f.write("   4: 0100007F:1F91 0100007F:9999 01 00000000:00000000 00:00000000 00000000  1000 0 5\n")  # connected
        with open(os.path.join(d, "tcp6"), "w") as f:
            f.write(hdr)
            f.write("   0: 00000000000000000000000001000000:2328 00000000000000000000000000000000:0000 0A "
                    "00000000:00000000 00:00000000 00000000  1000 0 6\n")  # [::1]:9000
        got = self.cli.tcp_listeners(1000, root=d)
        self.assertEqual(got, {8080: "127.0.0.1", 7401: "127.0.0.1", 9000: "::1"})

    def test_unix_listeners_only_own_listening_sockets(self):
        import socket
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        path = os.path.join(d, "s.sock")
        s = socket.socket(socket.AF_UNIX)
        s.bind(path)
        s.listen(1)
        self.addCleanup(s.close)
        self.assertIn(path, self.cli.unix_listeners(os.getuid()))
        self.assertNotIn(path, self.cli.unix_listeners(os.getuid() + 1))

    def test_mux_carries_both_directions_and_half_close(self):
        import socket
        import threading
        cli = self.cli
        a, b = socket.socketpair()                      # the bridge stream
        srv = socket.socket(socket.AF_UNIX)             # a "submit host" service
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        sp = os.path.join(d, "svc.sock")
        srv.bind(sp)
        srv.listen(1)

        def serve():
            c, _ = srv.accept()
            data = b""
            while True:
                chunk = c.recv(4096)
                if not chunk:
                    break
                data += chunk
            c.sendall(data.upper())
            c.close()
        threading.Thread(target=serve, daemon=True).start()

        def opener(t):
            s = socket.socket(socket.AF_UNIX)
            s.connect(sp)
            return s
        near = cli.Mux(a.recv, a.sendall, odd=True, opener=lambda t: None, token="t")
        far = cli.Mux(b.recv, b.sendall, odd=False, opener=opener, token="t")
        for m in (near, far):
            threading.Thread(target=m.run, daemon=True).start()
            m.hello()
        x, y = socket.socketpair()                      # a client inside the job
        near.open(y, {"k": "unix", "i": 0})
        x.sendall(b"hello " * 20000)
        x.shutdown(socket.SHUT_WR)
        x.settimeout(10)
        got = b""
        while True:
            chunk = x.recv(65536)
            if not chunk:
                break
            got += chunk
        self.assertEqual(got, b"HELLO " * 20000)

    def test_mux_rejects_wrong_token(self):
        import socket
        import threading
        a, b = socket.socketpair()
        near = self.cli.Mux(a.recv, a.sendall, odd=True, opener=lambda t: None, token="right")
        far = self.cli.Mux(b.recv, b.sendall, odd=False, opener=lambda t: None, token="wrong")
        t = threading.Thread(target=far.run, daemon=True)
        t.start()
        near.hello()
        t.join(5)
        self.assertTrue(far.dead.is_set())
        self.assertFalse(far.ready.is_set())
