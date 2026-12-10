# drag.py HOST X0 Y0 X1 Y1: press at X0,Y0, move with the button held to X1,Y1, release
import sys, io, time, numpy as np
from PIL import Image
sys.path.insert(0, __import__("os").path.join(__import__("os").path.dirname(__import__("os").path.abspath(__file__)), ".."))
import macg3_mouse as m
def _shot(self):
    png = self.sh("d=%s; echo screenshot > /dev/MiSTer_cmd; sleep 4; cat \"$d/$(ls -t $d | head -1)\"" % m.SHOTS, binary=True)
    return np.array(Image.open(io.BytesIO(png)).convert("RGB"))
m.Board._shot = _shot
h = sys.argv[1]; x0, y0, x1, y1 = map(int, sys.argv[2:6])
b = m.Board(h, "./g3core"); t = m.load_cursor()
m.goto(b, t, x0, y0); b.mouse([], btn=1); time.sleep(0.5)
try:
    m.goto(b, t, x1, y1, btn=1); time.sleep(1.0)
finally:
    b.mouse([], btn=0)
print(b.lowmem())
