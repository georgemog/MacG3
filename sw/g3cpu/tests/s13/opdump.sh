#!/bin/sh
# jit-speed13 jit/0253: dump the OPCNT tables (header + record arrays, entries) named by the [OPCNT] hdr line of
# fwlog $1 (written right after the doorbell-5 report) to $2.rec / $2.ent (use /tmp: tens of MB, never /media/fat)
L=$(grep -a '^\[OPCNT\] hdr' "$1" | tail -1)
[ -n "$L" ] || { echo "opdump: no [OPCNT] hdr in $1"; exit 1; }
set -- $L "$2"; O=${19}
PA=$4; NE=$8; MR=${10}; EO=${18}
A=$(printf %x $((0x$PA))); R=$(printf %x $((65536 + 16 * MR))); E=$(printf %x $((0x$PA + EO))); N=$(printf %x $((4 * NE)))
./memdump $A $R $O.rec && ./memdump $E $N $O.ent && ls -la $O.rec $O.ent
