#!/usr/bin/env python3
"""
noati.py ORIG.mkext ISO_IN ISO_OUT -- Jaguar install CD without the ATIRagePro accelerator (docs/jaguar.md).
ORIG.mkext = System/Library/Extensions.mkext copied from ISO_IN (mount it read-only first). ATIRagePro's entry
becomes its plist minus IOKitPersonalities and CFBundleExecutable (uncompressed, written into the old module
region, no binary), the mkext Adler-32 is redone, and every changed 2 KB chunk is written into a copy of the ISO at
the (unique) place the original chunk sits (the mkext is not contiguous in the ISO). The mkext length, the file
size and the HFS+ catalog do not change. Writes ORIG.mkext.noati too.
"""
import os,re,shutil,struct,sys,zlib
d=bytearray(open(sys.argv[1],'rb').read()); orig=bytes(d)
L=struct.unpack('>I',d[8:12])[0]; num=struct.unpack('>I',d[20:24])[0]
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__))); from mkext import lzss
for k in range(num):
    e=32+k*32; po,pc,pf,pm,mo,mc,mf,mm=struct.unpack('>8I',d[e:e+32])
    pl=bytes(d[po:po+pf]) if pc==0 else lzss(bytes(d[po:po+pc]),pf)
    if b'<string>com.apple.ATIRagePro</string>' not in pl: continue
    new=re.sub(rb'\s*<key>IOKitPersonalities</key>\s*<dict>.*?</dict>\s*</dict>',b'',pl,flags=re.S)
    new=new.replace(b'<key>CFBundleExecutable</key>\n\t<string>ATIRagePro</string>',b'')
    new=re.sub(rb'\s*<key>CFBundleExecutable</key>\s*<string>ATIRagePro</string>',b'',new)
    assert b'IOKitPersonalities' not in new and b'CFBundleExecutable' not in new, new
    region=mc if mc else mf
    assert len(new)<=region, (len(new),region)
    print('kext',k,'plist',len(pl),'->',len(new),'module region',region,'at',hex(mo))
    d[mo:mo+len(new)]=new; d[mo+len(new):mo+region]=bytes(region-len(new))
    d[e:e+32]=struct.pack('>8I',mo,0,len(new),pm,0,0,0,0)
    print(new.decode())
d[12:16]=struct.pack('>I',zlib.adler32(bytes(d[16:L])))
open(sys.argv[1]+'.noati','wb').write(d)
shutil.copyfile(sys.argv[2],sys.argv[3])
iso=open(sys.argv[3],'r+b'); data=open(sys.argv[2],'rb').read()
n=0
for c in range(0,len(d),2048):
    if d[c:c+2048]==orig[c:c+2048]: continue
    oc=orig[c:c+2048]; i=data.find(oc); assert i>=0 and data.find(oc,i+1)<0, ('chunk not unique',c)
    if len(oc)<2048: pass
    iso.seek(i); iso.write(bytes(d[c:c+2048])); n+=1; print('chunk',hex(c),'-> iso',hex(i))
iso.close(); print('patched chunks',n)
