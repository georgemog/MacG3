#!/bin/sh
# jit-speed14: back to the kit (caller holds no lock): md5 check, then the kit core boots the kit guest idle at the Finder
K=/media/fat/macg3
md5sum /media/fat/_Computer/MacG3.rbf $K/main/jitrom.bin /media/fat/config/MacG3.s0 $K/main/pram.bin
touch /media/fat/config/MacG3.s0
echo load_core /media/fat/_Computer/MacG3.rbf > /dev/MiSTer_cmd
echo "$(date +%T) kit core loaded" >> $K/s16b/chain.log
