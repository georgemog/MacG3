#!/bin/sh
# gk.sh HOST cmd...  : ADB keys on the board guest.  cmds: t:text (lower-case letters/digits/space) | c:X (Cmd-X) | k:0xNN (tap) | s:N (sleep)
H=$1; shift; S="cd /media/fat/macg3/main"
km() { case $1 in a) echo 0x00;; b) echo 0x0B;; c) echo 0x08;; d) echo 0x02;; e) echo 0x0E;; f) echo 0x03;; g) echo 0x05;; h) echo 0x04;;
 i) echo 0x22;; j) echo 0x26;; k) echo 0x28;; l) echo 0x25;; m) echo 0x2E;; n) echo 0x2D;; o) echo 0x1F;; p) echo 0x23;; q) echo 0x0C;;
 r) echo 0x0F;; s) echo 0x01;; t) echo 0x11;; u) echo 0x20;; v) echo 0x09;; w) echo 0x0D;; x) echo 0x07;; y) echo 0x10;; z) echo 0x06;;
 0) echo 0x1D;; 1) echo 0x12;; 2) echo 0x13;; 3) echo 0x14;; 4) echo 0x15;; 5) echo 0x17;; 6) echo 0x16;; 7) echo 0x1A;; 8) echo 0x1C;; 9) echo 0x19;; _) echo 0x31;; .) echo 0x2F;; esac; }
for a in "$@"; do
  case $a in
   t:*) for c in $(echo "${a#t:}" | tr ' ' '_' | sed 's/./& /g'); do S="$S; ./g3core adb tap $(km $c) >/dev/null; sleep 0.15"; done ;;
   c:*) S="$S; ./g3core adb down 0x37 >/dev/null; sleep 0.2; ./g3core adb tap $(km ${a#c:}) >/dev/null; sleep 0.2; ./g3core adb up 0x37 >/dev/null; sleep 0.4" ;;
   k:*) S="$S; ./g3core adb tap ${a#k:} >/dev/null; sleep 0.3" ;;
   s:*) S="$S; sleep ${a#s:}" ;;
  esac
done
ssh -o BatchMode=yes $H "$S"
