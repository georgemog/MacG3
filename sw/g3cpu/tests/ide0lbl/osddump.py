import sys, os
# osddump.py OUT [OSDBUF OSD_SIZE] -- MiSTer_MacG3's OSD buffer (addresses: nm MiSTer.elf of the running build,
# _ZL6osdbuf / _ZL8osd_size; default = 8919314f: 0x1e4628 / 0x17c5d0, docs/osd_menu.md §7.9)
pid = None
for p in os.listdir('/proc'):
    if not p.isdigit(): continue
    try:
        if os.readlink('/proc/%s/exe' % p).endswith('/MiSTer_MacG3'): pid = p
    except OSError: pass
f = open('/proc/%s/mem' % pid, 'rb'); ob, os_ = (int(sys.argv[2], 16), int(sys.argv[3], 16)) if len(sys.argv) > 3 else (0x1e4628, 0x17c5d0)
f.seek(os_); sz = f.read(4); f.seek(ob); d = f.read(8192)
open(sys.argv[1], 'wb').write(sz + d)
