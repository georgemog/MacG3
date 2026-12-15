#!/bin/bash
# go.sh <outname> N [first] [TBENV...]  (s16b copy of ob2's)
S=/private/tmp/claude-501/-Volumes-Home-nigelshearman-Development-MacG3/425ec1bb-0ba4-42ef-b0ba-15f038ed49d8/scratchpad/ox
O=$1; N=$2; F=${3:-1}; shift 3
cd $S
GMAC=0:5:2:2b:47:6c BD=root@192.168.1.98 SUBNET=192.168.1 SC=$S/g/ssh_config H=/media/fat/macg3/s16b/ox/$O TBENV="SHOT0=0 BIN=/media/fat/macg3/ob2/bin $* SECS=600" caffeinate -i ./osxprof.sh $S/runs/$O $N $F
