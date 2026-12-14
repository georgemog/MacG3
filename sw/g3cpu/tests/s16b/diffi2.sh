#!/bin/sh
# diffi of linux/ppc-$1 at heat 0 and 0x80000009, each under board.lock
cd /media/fat/macg3/s16b || exit 1
B=$1 flock /media/fat/macg3/board.lock sh diffi.sh 0
B=$1 flock /media/fat/macg3/board.lock sh diffi.sh 0x80000009
