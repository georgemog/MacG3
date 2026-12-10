# MacG3 boot profiling hook (sourced by /etc/rc as root on the test disk MacOSPuma2_prof.img only)
HL=/Users/Shared/macg3_hook.log
echo "hook start $(date +%s)" > $HL
if [ -f /Users/Shared/macg3_pslog.on ]; then
  # every PSDT s until 240 s after the hook: epoch, then ps (pid ppid cpu-time command)
  PSDT=$(cat /Users/Shared/macg3_pslog.on)
  /usr/bin/perl -e '$dt=shift; open L, ">/Users/Shared/macg3_pslog.txt"; select L; $|=1; $t0=time;
    while (time - $t0 < 240) { print "T ", time, "\n"; print `/bin/ps -axo pid,ppid,time,command`; sleep $dt }' ${PSDT:-5} &
fi
# kext load addresses (needs root), after the boot settles
( sleep 200; /usr/sbin/kmodstat > /Users/Shared/macg3_kmodstat.txt 2>&1 ) &
