# 1 ms read-only poll of the BMac host window (LW 0xFF223000), like the 12-19 bmpoll.py; exits after N s or if the core changes
import mmap, os, struct, sys, time
N=float(sys.argv[1]); f=os.open('/dev/mem', os.O_RDONLY|os.O_SYNC)
m=mmap.mmap(f, 0x4000, mmap.MAP_SHARED, mmap.PROT_READ, offset=0xFF220000)
t0=time.time(); n=0
while time.time()-t0 < N:
    if n % 1000 == 0 and open('/tmp/CORENAME').read().strip() != 'MacG3': break
    struct.unpack_from('<IIII', m, 0x3020); n += 1; time.sleep(0.001)
print('polls', n)
