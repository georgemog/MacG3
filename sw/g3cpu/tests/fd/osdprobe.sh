#!/bin/sh
# osdprobe.sh -- check that injected keys reach the MiSTer OSD (guest off): F12, DOWN x3, ENTER should open the
# Floppy file browser, which Main_MiSTer announces in /tmp/FILESELECT ("active") + /tmp/FULLPATH; then ESC.
cd /media/fat/macg3/main || exit 1
rm -f /tmp/FILESELECT /tmp/FULLPATH
python3 fd/osdkey.py "$@"
echo "FILESELECT: $(cat /tmp/FILESELECT 2>/dev/null)  FULLPATH: $(cat /tmp/FULLPATH 2>/dev/null)"
python3 fd/osdkey.py ESC wait:0.5 ESC
echo "after ESC: FILESELECT $(cat /tmp/FILESELECT 2>/dev/null)"
