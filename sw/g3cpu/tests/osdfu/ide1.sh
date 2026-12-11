#!/bin/sh
# ide1.sh TAG MGL -- scripted 9.2.2 boot from the disk with Mac-OS-9.2.2.iso as the ATAPI CD on IDE1 (docs/osd_menu.md §7.3)
D=/media/fat/macg3/osdfu; cd $D; R=res/$1; mkdir -p $R; rm -f progress.txt
KIT=$D OS=922 IMGOVR=/media/usb0/games/MacG3/macos922_osd.img MGL=$2 MMIDLE=0 BOOT=hd CDBUS=ide1 \
  CD=/media/usb0/games/MacG3/cdb/Mac-OS-9.2.2.iso SECS=200 FINDEREND=10 sh run_main.sh > $R/run_main.out 2>&1
cp progress.txt disk.log $R/; grep -E "seam|OF ok|FINDER|Shut Down|shutdown" $R/run_main.out $R/progress.txt | cut -c1-160 | head -8
