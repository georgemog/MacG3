import sys,os
# Dump MiSTer_MacG3's OSD buffer (docs/osd_menu.md s1 "OSD pictures"). Addresses from nm MiSTer.elf of the running build.
pid=None
for p in os.listdir('/proc'):
    if not p.isdigit(): continue
    try:
        if os.readlink('/proc/%s/exe'%p).endswith('/MiSTer_MacG3'): pid=p
    except OSError: pass
f=open('/proc/%s/mem'%pid,'rb'); f.seek(0x17b5d0); sz=f.read(4); f.seek(0x1e3628); d=f.read(8192)
open(sys.argv[1],'wb').write(sz+d)
