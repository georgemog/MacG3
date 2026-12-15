#!/bin/bash
# OS X boot timing driver (runs on the Mac). usage: osxprof.sh <outdir> N [first]
# Per boot: starts tb1.sh on MiSTer2, waits for "0 bootr", reads the guest once at bootr+GWAIT s over ssh
# (guest_collect.sh; ssh config $SC: host "guest"), measures the Mac-board clock offset, copies the board's files back.
# The guest's DHCP address changes between boots, so before the read it ping-sweeps $SUBNET.2-254 and tries every
# address ARP gives for the guest MAC, taking the one whose kern.boottime is this boot's (MiSTer1 may run a MacG3 guest
# with the same MAC); ssh gets it as -o HostName (the config needs a HostKeyAlias so the host key check holds).
# env TBENV: board-side env for tb1.sh (e.g. "PROF=1000 FW=/media/fat/macg3/osxprof/bin/jitromprof.bin");
# H (board dir, default /media/fat/macg3/osxprof); BD (board ssh target, default MiSTer2); SUBNET (guest /24,
# default: the board address without its last octet).
O=$1; N=${2:-10}; I=${3:-1}; GWAIT=${GWAIT:-235}; BD=${BD:-root@192.168.1.98}; SUBNET=${SUBNET:-$(echo ${BD#*@} | cut -d. -f1-3)}; H=${H:-/media/fat/macg3/osxprof}
SC=${SC:?ssh config with Host guest}; HERE=$(cd "$(dirname "$0")" && pwd); GMAC=${GMAC:-2:47:33:2b:47:6c}
mkdir -p "$O"; scp -q "$HERE/tb1.sh" $BD:$H/tb1.sh
off() { local a b m; a=$(python3 -c 'import time;print(time.time())'); b=$(ssh -o BatchMode=yes -o ConnectTimeout=10 $BD date +%s.%N)
  m=$(python3 -c 'import time;print(time.time())'); python3 -c "print('mac_minus_board', ($a+$m)/2-$b, 'rtt', $m-$a)"; }
findguest() {  # $1 = Mac epoch of bootr; prints the guest address whose kern.boottime is in [bootr, bootr+90]
  local ip bt
  for i in $(seq 2 254); do ping -c 1 -t 1 $SUBNET.$i > /dev/null 2>&1 & done; wait
  for ip in $(arp -an | awk -v m="$GMAC" '$4 == m {gsub(/[()]/, "", $2); print $2}' | sort -u); do
    bt=$(ssh -F "$SC" -o HostName=$ip -o ConnectTimeout=8 guest sysctl -n kern.boottime 2>/dev/null) || continue
    python3 -c "import calendar,time,sys; a=' '.join(sys.argv[2:]); t=int(a) if a.isdigit() else calendar.timegm(time.strptime(a, '%a %b %d %H:%M:%S %Y')); sys.exit(0 if $1 - 5 <= t <= $1 + 90 else 1)" x $bt && { echo $ip; return; }
  done
}
while [ $I -le $N ]; do
  D=$O/b$I; mkdir -p $D; echo "$(date +%T) boot $I start" | tee -a $O/osxprof.log
  ssh -o BatchMode=yes -o ConnectTimeout=10 $BD "rm -rf $H/b$I; $TBENV setsid nohup sh $H/tb1.sh $H/b$I > $H/b$I.log 2>&1 < /dev/null &"
  until ssh -o BatchMode=yes -o ConnectTimeout=10 $BD "grep -q bootr $H/b$I/t0.txt 2>/dev/null"; do sleep 3; done
  B=$(ssh -o BatchMode=yes -o ConnectTimeout=10 $BD "grep bootr $H/b$I/t0.txt" | awk '{print $2}')
  off > $D/offset_pre.txt; MO=$(awk '{print $2}' $D/offset_pre.txt)
  T=$(python3 -c "print($B + $MO + $GWAIT)")
  python3 -c "import time; time.sleep(max(0, $T - time.time()))"
  GIP=$(findguest $(python3 -c "print($B + $MO)")); echo "$(date +%T) boot $I: guest ${GIP:-not found}" >> $O/osxprof.log
  { echo "mac_before $(python3 -c 'import time;print(time.time())') guest_ip ${GIP:-none}"
    ssh -F "$SC" ${GIP:+-o HostName=$GIP} guest /bin/sh -s < "$HERE/guest_collect.sh"
    echo "ssh_exit $? mac_after $(python3 -c 'import time;print(time.time())')"; } > $D/guest.txt 2>&1
  ssh -F "$SC" ${GIP:+-o HostName=$GIP} guest cat /var/account/acct > $D/acct.bin 2>/dev/null || rm -f $D/acct.bin
  until ssh -o BatchMode=yes -o ConnectTimeout=10 $BD "[ -e $H/b$I/done ]"; do sleep 10; done
  off > $D/offset_post.txt
  scp -q -r $BD:$H/b$I/. $D/
  echo "$(date +%T) boot $I: $(grep -E 'Shut Down|shutdown failed' $D/progress.txt | tail -1)" | tee -a $O/osxprof.log
  I=$((I + 1))
done
echo "$(date +%T) done" >> $O/osxprof.log
