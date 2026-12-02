"""Exercise real broker processes with a local fixture child on CLT-only macOS."""
import concurrent.futures
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid


def run(helper, root):
    child = root / "child.sh"
    child.write_text('echo "$$" >> "$DSH_HOME/starts"\n'
                     'while [ ! -e "$DSH_HOME/done" ]; do /bin/sleep 0.1; done\n'
                     'if [ -e "$DSH_HOME/hold-descendant" ]; then\n'
                     '  (while [ ! -e "$DSH_HOME/drain" ]; do /bin/sleep 0.1; done) &\n'
                     '  touch "$DSH_HOME/leader-exiting"\n'
                     'fi\n')
    processes = []
    homes = set()

    def spawn(profile, home, agents, parent_exits=False):
        launch = str(uuid.uuid4())
        socket = root / (launch + ".sock")
        home.mkdir(parents=True, exist_ok=True)
        agents.mkdir(parents=True, exist_ok=True)
        homes.add(home)
        reader, writer = os.pipe()
        try:
            args = [helper, "--manager-root", root, "--socket", socket,
                    "--record", root / (launch + ".json"), "--bootstrap-fd", str(reader),
                    "--launch-id", launch, "--version-id", "1.0.0",
                    "--node", "/bin/sh", "--dsh-cli", child, "--profile", profile,
                    "--dsh-home", home, "--agents-home", agents, "--port", "0"]
            if parent_exits:
                # End the spawning process before releasing the bootstrap credential. The broker
                # cannot launch its child or publish the receipt until after the parent is gone.
                bridge = ("import subprocess,sys; subprocess.Popen(sys.argv[2:], "
                          "pass_fds=(int(sys.argv[1]),), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)")
                subprocess.run([sys.executable, "-c", bridge, str(reader), *args], pass_fds=(reader,), check=True)
                if socket.exists() or (root / (launch + ".json")).exists():
                    raise RuntimeError("Broker published evidence before bootstrap")
            else:
                proc = subprocess.Popen(args, pass_fds=(reader,), stderr=subprocess.PIPE, stdout=subprocess.DEVNULL)
                processes.append(proc)
            os.write(writer, os.urandom(32))
        finally:
            os.close(writer)
            os.close(reader)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and (parent_exits or proc.poll() is None) and not socket.exists():
            time.sleep(0.02)
        if parent_exits:
            if not socket.exists():
                raise RuntimeError("Broker did not survive its parent")
            return socket
        if not socket.exists():
            if proc.wait(timeout=2) == 0 or proc.stderr.read().strip() != b"lock.contention":
                raise RuntimeError("Broker failed without reporting writer contention")
            return None
        return proc

    home, agents = root / "dsh-home", root / "agents-home"
    other_home, other_agents = root / "other-home", root / "other-agents"
    try:
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            attempts = [pool.submit(spawn, profile, home, agents) for profile in ("web", "alternate")]
            results = [attempt.result() for attempt in attempts]
        winners = [proc for proc in results if proc is not None]
        if len(winners) != 1:
            raise RuntimeError("Concurrent launches did not elect exactly one writer")
        # Aliases and nested roots still overlap the fixed home.
        alias = root / "alias"
        alias.symlink_to(home, target_is_directory=True)
        if spawn("nested", alias / "nested", root / "nested-agents") is not None:
            raise RuntimeError("A nested root acquired a conflicting lease")
        if spawn("other", other_home, other_agents) is None:
            raise RuntimeError("Independent roots blocked each other")
        (home / "hold-descendant").touch()
        (home / "done").touch()
        deadline = time.monotonic() + 5
        while not (home / "leader-exiting").exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        if not (home / "leader-exiting").exists():
            raise RuntimeError("Fixture leader did not exit")
        leader_pid = int((home / "starts").read_text().strip())
        while time.monotonic() < deadline:
            try:
                os.kill(leader_pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.02)
        else:
            raise RuntimeError("Fixture leader was not reaped")
        if spawn("web", home, agents) is not None:
            raise RuntimeError("A surviving descendant lost the writer lease")
        (home / "drain").touch()
        if winners[0].wait(timeout=10) != 0:
            raise RuntimeError("The first broker did not exit cleanly")
        for name in ("hold-descendant", "done"):
            (home / name).unlink()
        if spawn("web", home, agents) is None:
            raise RuntimeError("Writer lease survived broker exit")
        for data_home, count in ((home, 2), (other_home, 1)):
            deadline = time.monotonic() + 5
            started = data_home / "starts"
            while time.monotonic() < deadline and (
                    not started.exists() or len(started.read_text().splitlines()) < count):
                time.sleep(0.02)
            if len(started.read_text().splitlines()) != count:
                raise RuntimeError("An extra fixture writer was spawned")
        if (alias / "nested" / "starts").exists():
            raise RuntimeError("Rejected root spawned a child")

        orphan_home, orphan_agents = root / "orphan-home", root / "orphan-agents"
        orphan_socket = spawn("orphan", orphan_home, orphan_agents, parent_exits=True)
        if spawn("orphan", orphan_home, orphan_agents) is not None:
            raise RuntimeError("Manager exit before receipt permitted a second writer")
        (orphan_home / "done").touch()
        deadline = time.monotonic() + 5
        while orphan_socket.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        if orphan_socket.exists():
            raise RuntimeError("Orphan broker did not drain")
    finally:
        for home in homes:
            (home / "done").touch()
            (home / "drain").touch()
        for proc in processes:
            proc.wait(timeout=12)
            proc.stderr.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="dsh-lock-", dir="/tmp") as directory:
        run(Path(sys.argv[1]).resolve(), Path(directory))
    print("Broker writer leases PASS (concurrent launches, overlapping roots, sibling roots, descendant exit, restart, parent exit before receipt)")
