#!/usr/bin/env python3
"""imgsync.py -- keep a Mac copy of a board disk image in step without moving all 4 GB (the board's exFAT USB disk
is mounted sync: ~7 MB/s writes, ~10 MB/s reads over scp).

  imgsync.py hash <img>                      (either side) print md5 of every 1 MiB chunk
  imgsync.py pull <board:img> <local img>    fetch the chunks that differ into the local copy
  imgsync.py push <local img> <board:img>    write the local chunks that differ into the board image (in place)

board = user@host; the script copies itself to /media/fat/macg3/ob2/imgsync.py on the board.
Run under the board lock when the guest could be using the image.
"""
import hashlib, os, subprocess, sys

C = 1 << 20
RB = "/media/fat/macg3/ob2/imgsync.py"


def hashes(path):
    out = []
    with open(path, "rb") as f:
        while True:
            b = f.read(C)
            if not b:
                break
            out.append(hashlib.md5(b).hexdigest())
    return out


def remote(host, *args, inp=None):
    return subprocess.run(["ssh", "-o", "BatchMode=yes", host, "python3", RB] + list(args), input=inp,
                          stdout=subprocess.PIPE, check=True).stdout


def main():
    cmd = sys.argv[1]
    if cmd == "hash":
        sys.stdout.write("\n".join(hashes(sys.argv[2])) + "\n")
    elif cmd == "read":     # board side: read <img> i j k ... -> raw chunks
        with open(sys.argv[2], "rb") as f:
            for i in sys.argv[3:]:
                f.seek(int(i) * C); sys.stdout.buffer.write(f.read(C))
    elif cmd == "write":    # board side: write <img> i j k ... <- raw chunks on stdin
        with open(sys.argv[2], "r+b") as f:
            for i in sys.argv[3:]:
                f.seek(int(i) * C); f.write(sys.stdin.buffer.read(C))
            f.flush(); os.fsync(f.fileno())
    elif cmd in ("pull", "push"):
        a, b = sys.argv[2], sys.argv[3]
        host, rimg = (a if cmd == "pull" else b).split(":", 1)
        limg = b if cmd == "pull" else a
        subprocess.run(["scp", "-q", os.path.abspath(__file__), "%s:%s" % (host, RB)], check=True)
        rh = remote(host, "hash", rimg).decode().split()
        lh = hashes(limg)
        diff = [i for i in range(max(len(rh), len(lh))) if i >= len(rh) or i >= len(lh) or rh[i] != lh[i]]
        print("%s: %d of %d chunks differ" % (cmd, len(diff), len(lh)))
        for s in range(0, len(diff), 64):
            part = [str(i) for i in diff[s:s + 64]]
            if cmd == "pull":
                data = remote(host, "read", rimg, *part)
                with open(limg, "r+b") as f:
                    for n, i in enumerate(part):
                        f.seek(int(i) * C); f.write(data[n * C:(n + 1) * C])
            else:
                with open(limg, "rb") as f:
                    data = b"".join((f.seek(int(i) * C), f.read(C))[1] for i in part)
                remote(host, "write", rimg, *part, inp=data)
        if diff:
            rh2 = remote(host, "hash", rimg).decode().split()
            print("in step" if rh2 == hashes(limg) else "MISMATCH after %s" % cmd)


if __name__ == "__main__":
    main()
