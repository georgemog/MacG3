#!/bin/sh
# shot.sh HOST OUT.png : Main_MiSTer screenshot (scaler output), newest file after 4 s
ssh -o BatchMode=yes $1 'echo screenshot > /dev/MiSTer_cmd; sleep 4; d=/media/fat/screenshots/MacG3; cat "$d/$(ls -t $d | head -1)"' > "$2"; file "$2" | cut -d: -f2
