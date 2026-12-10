#!/bin/sh
# Run in the OS X 10.1 guest over ssh (as admin, sh -s): timestamps for the boot that is running.
echo "guest_date $(date +%s)"
sysctl kern.boottime; uptime; sysctl hw.vectorunit hw.cpusubtype 2>&1
echo "== wtmp"; perl -e 'open F,"/var/log/wtmp" or die; binmode F; local $/=\36; my @r; while(<F>){my($l,$n,$h,$t)=unpack("A8A8A16N",$_); push @r,"$t $l $n $h"} print "$_\n" for @r[-8..-1]'
echo "== files"; ls -lTc /var/run /var/tmp /dev/console; ls -lTca /tmp
echo "== ps"; ps -axo pid,ppid,user,time,command
echo "== vm"; vm_stat
echo "== syslog"; perl -e 'my @l=<>; my $i=0; for(0..$#l){$i=$_ if $l[$_]=~/syslogd: restart/} print @l[$i..$#l]' /var/log/system.log
echo "== bootstamp"; cat /Users/Shared/bootstamp.log 2>&1
