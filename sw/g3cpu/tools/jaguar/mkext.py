#!/usr/bin/env python3
# mkext.py MKEXT OUTDIR [ID-SUBSTRING] -- list / extract kexts (plist + binary) from a Mac OS X mkext v1 (LZSS).
import sys,struct,re,os
def lzss(src,n):
    N,F,TH=4096,18,2; text=bytearray(b' '*(N-F))+bytearray(F); r=N-F; out=bytearray(); i=0; flags=0
    while i<len(src) and len(out)<n:
        flags>>=1
        if not flags&0x100:
            flags=src[i]|0xff00; i+=1
        if flags&1:
            c=src[i]; i+=1; out.append(c); text[r]=c; r=(r+1)&(N-1)
        else:
            a=src[i]; b=src[i+1]; i+=2; a|=(b&0xf0)<<4; l=(b&0x0f)+TH
            for k in range(l+1):
                c=text[(a+k)&(N-1)]; out.append(c); text[r]=c; r=(r+1)&(N-1)
    return bytes(out[:n])
if __name__ == '__main__':
    d=open(sys.argv[1],'rb').read(); od=sys.argv[2]
    magic,sig,length,adler,ver,num,cpu,sub=struct.unpack('>4s4sIIIIii',d[:32])
    print(magic,sig,num)
    for k in range(num):
        e=d[32+k*32:32+k*32+32]
        po,pc,pf,pm,mo,mc,mf,mm=struct.unpack('>8I',e)
        pl=d[po:po+pf] if pc==0 else lzss(d[po:po+pc],pf)
        m=re.search(rb'<key>CFBundleIdentifier</key>\s*<string>([^<]*)</string>',pl); bid=m.group(1).decode() if m else f'k{k}'
        v=re.search(rb'<key>CFBundleVersion</key>\s*<string>([^<]*)</string>',pl)
        if len(sys.argv)>3 and sys.argv[3] not in bid: continue
        print(k,bid,v.group(1).decode() if v else '',mf)
        open(os.path.join(od,bid+'.plist'),'wb').write(pl)
        if mo: open(os.path.join(od,bid+'.bin'),'wb').write(d[mo:mo+mf] if mc==0 else lzss(d[mo:mo+mc],mf))
