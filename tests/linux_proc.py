import os
import sys


def listen_pids(port):
    inodes = set()
    for name in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            lines = open(name).read().splitlines()[1:]
        except OSError:
            continue
        for ln in lines:
            f = ln.split()
            if len(f) < 10:
                continue
            try:
                lport = int(f[1].split(":")[1], 16)
            except Exception:
                continue
            if lport == port and f[3] == "0A":
                inodes.add(f[9])
    pids = []
    if inodes:
        for d in os.listdir("/proc"):
            if not d.isdigit():
                continue
            try:
                for fd in os.listdir("/proc/%s/fd" % d):
                    try:
                        t = os.readlink("/proc/%s/fd/%s" % (d, fd))
                    except OSError:
                        continue
                    if t.startswith("socket:[") and t[8:-1] in inodes:
                        pids.append(int(d))
                        break
            except OSError:
                continue
    for p in sorted(set(pids)):
        print(p)


def proc_info(pid):
    try:
        exe = os.readlink("/proc/%d/exe" % pid)
    except OSError:
        print("")
        return
    try:
        cmd = open("/proc/%d/cmdline" % pid, "rb").read().replace(b"\0", b" ").decode("utf-8", "ignore").strip()
    except OSError:
        cmd = ""
    if "server.py" in cmd:
        exe = "/shim/pythonw.exe"
        cmd = "pythonw.exe server.py"
    else:
        exe = "/shim/python.exe"
    print(exe + "\n" + cmd)


if __name__ == "__main__":
    if sys.argv[1] == "listen":
        listen_pids(int(sys.argv[2]))
    else:
        proc_info(int(sys.argv[2]))
