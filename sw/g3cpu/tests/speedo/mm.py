# mm.py: macg3_mouse.py with a slower screenshot read (wait 4 s, newest file): Main_MiSTer's PNG of a 1152x870
# screen is not complete when the stock size-stable loop reads it.
import sys, io, numpy as np
from PIL import Image
sys.path.insert(0, __import__("os").path.join(__import__("os").path.dirname(__import__("os").path.abspath(__file__)), ".."))
import macg3_mouse as m
def _shot(self):
    png = self.sh("d=%s; mkdir -p $d; echo screenshot > /dev/MiSTer_cmd; sleep 4; cat \"$d/$(ls -t $d | head -1)\"" % m.SHOTS, binary=True)
    return np.array(Image.open(io.BytesIO(png)).convert("RGB"))
m.Board._shot = _shot
sys.argv[0] = m.__file__
sys.exit(m.main())
