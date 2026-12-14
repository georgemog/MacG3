import sys, struct
from PIL import Image
raw=open(sys.argv[1],'rb').read()
size=struct.unpack('<i',raw[:4])[0]; d=raw[4:]
if size not in (8,16): size=16
W,H=256,size*8; sc=3
img=Image.new('RGB',(W,H),(0,0,96))
px=img.load()
for line in range(size):
    for x in range(W):
        b=d[line*256+x]
        for y in range(8):
            if b>>y&1: px[x,line*8+y]=(255,255,255)
img=img.resize((W*sc,H*sc),Image.NEAREST); img.save(sys.argv[2])
