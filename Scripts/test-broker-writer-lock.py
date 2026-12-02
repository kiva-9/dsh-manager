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

    def spawn(name, configured, actual, parent_exits=False):
        launch = uuid.uuid4().hex
        socket = root / (launch + ".sock")
        configured.mkdir(parents=True, exist_ok=True)
        actual.mkdir(parents=True, exist_ok=True)
        homes.add(actual)
        reader, writer = os.pipe()
        try:
            args = [helper, "--manager-root", root, "--socket", socket,
                    "--record", root / (launch + ".json"), "--bootstrap-fd", str(reader),
                    "--launch-id", launch, "--instance-id", name, "--activation-id", launch,
                    "--runtime-generation-id", launch, "--data-generation-id", launch,
                    "--node", "/bin/sh", "--dsh-cli", child, "--profile", name,
                    "--configured-dsh-home", configured, "--configured-agents-home", configured / "agents",
                    "--dsh-home", actual, "--agents-home", actual / "agents", "--host", "127.0.0.1", "--port", "0"]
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

    configured = root / "configured"
    first, second = root / "data-1", root / "data-2"
    try:
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            attempts = [pool.submit(spawn, "alpha", configured, home) for home in (first, second)]
            results = [attempt.result() for attempt in attempts]
        if sum(p is not None for p in results) != 1:
            raise RuntimeError("Concurrent launches did not elect exactly one writer")
        winner = 0 if results[0] is not None else 1
        active_home = (first, second)[winner]
        # A different instance and profile cannot claim an overlapping root via an alias.
        alias = root / "configured-alias"
        alias.symlink_to(configured, target_is_directory=True)
        if spawn("nested", alias / "nested", root / "data-nested") is not None:
            raise RuntimeError("A nested root acquired a conflicting lease")
        if spawn("other", root / "other", root / "data-other") is None:
            raise RuntimeError("Independent roots blocked each other")
        (active_home / "hold-descendant").touch()
        (active_home / "done").touch()
        deadline = time.monotonic() + 5
        while not (active_home / "leader-exiting").exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        if not (active_home / "leader-exiting").exists():
            raise RuntimeError("Fixture leader did not exit")
        leader_pid = int((active_home / "starts").read_text().strip())
        while time.monotonic() < deadline:
            try:
                os.kill(leader_pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.02)
        else:
            raise RuntimeError("Fixture leader was not reaped")
        if spawn("alpha", configured, (first, second)[1 - winner]) is not None:
            raise RuntimeError("A surviving descendant lost the writer lease")
        (active_home / "drain").touch()
        if results[winner].wait(timeout=10) != 0:
            raise RuntimeError("The first broker did not exit cleanly")
        if spawn("alpha", configured, (first, second)[1 - winner]) is None:
            raise RuntimeError("Writer lease survived broker exit")
        for home in (first, second, root / "data-other"):
            deadline = time.monotonic() + 5
            while not (home / "starts").exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            if len((home / "starts").read_text().splitlines()) != 1:
                raise RuntimeError("An extra fixture writer was spawned")
        if (root / "data-nested" / "starts").exists():
            raise RuntimeError("Rejected root spawned a child")

        orphan_home, orphan_config = root / "orphan-data", root / "orphan-config"
        orphan_socket = spawn("orphan", orphan_config, orphan_home, parent_exits=True)
        if spawn("orphan", orphan_config, root / "orphan-second") is not None:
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
