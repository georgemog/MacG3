#!/bin/bash
# loops.sh IP OUT: install hook, then idle/fork/exec/sh loops (30 s each) in the guest; Mac epochs to OUT/marks.txt
S=/private/tmp/claude-501/-Volumes-Home-nigelshearman-Development-MacG3/425ec1bb-0ba4-42ef-b0ba-15f038ed49d8/scratchpad/ox
IP=$1; O=$2; mkdir -p $O
ssh -F $S/g/ssh_config -o HostName=$IP guestn "/bin/sh -c \"rm -f /Users/Shared/macg3_rchook.sh; cat > /Users/Shared/macg3_rchook.sh\"" < $S/macg3_rchook.sh
ssh -F $S/g/ssh_config -o HostName=$IP guestn 'md5 /Users/Shared/macg3_rchook.sh' > $O/hook_md5.txt 2>&1
m() { echo "$1 $(python3 -c 'import time;print(time.time())')" >> $O/marks.txt; }
g() { ssh -F $S/g/ssh_config -o HostName=$IP guest "perl -e '$1'" >> $O/guest.txt 2>&1; }
m idle; g 'sleep 10; print "idle\n"'
m fork; g '$t=time; $n=0; while(time-$t<30){ my $p=fork(); unless($p){exit 0} waitpid($p,0); $n++ } printf "fork %.1f ms\n", 30000/$n'
m exec; g '$t=time; $n=0; while(time-$t<30){ system("/usr/bin/true"); $n++ } printf "exec %.1f ms\n", 30000/$n'
m sh; g '$t=time; $n=0; while(time-$t<30){ system("/bin/sh","-c","/usr/bin/true"); $n++ } printf "sh %.1f ms\n", 30000/$n'
m end
# s16b: app launch (TextEdit via LaunchServices, as the logged-in user): wall from `open` until TextEdit's CPU time
# stops growing for 2 s (polled every 0.25 s in the guest), and its CPU time then; cold (first) and warm (after quit)
app() { ssh -F $S/g/ssh_config -o HostName=$IP guestn "/usr/bin/perl /Users/Shared/applaunch.pl $1" >> $O/guest.txt 2>&1; }
ssh -F $S/g/ssh_config -o HostName=$IP guestn "/bin/sh -c 'rm -f /Users/Shared/applaunch.pl; cat > /Users/Shared/applaunch.pl'" < $S/applaunch.pl
m app1; app 1; m app1end
ssh -F $S/g/ssh_config -o HostName=$IP guestn "/usr/bin/perl -e 'kill 15, map { /^\\s*(\\d+)/; \$1 } grep { /TextEdit/ } \`/bin/ps -axco pid,command\`'" >> $O/guest.txt 2>&1; sleep 5
m app2; app 2; m app2end
ssh -F $S/g/ssh_config -o HostName=$IP guestn "/usr/bin/perl -e 'kill 15, map { /^\\s*(\\d+)/; \$1 } grep { /TextEdit/ } \`/bin/ps -axco pid,command\`'" >> $O/guest.txt 2>&1
m end2
