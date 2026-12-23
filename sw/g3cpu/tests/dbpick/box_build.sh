#!/bin/bash
# full compile at qsf seed 9, then fitter-only on seeds 1 2 5; record clk_sys + overall slack, worst paths, rbf per seed
exec 9>~/macg3-box.lock; flock 9
Q=/opt/altera/17.0/quartus/bin; cd ~/Development/MacG3-dbpick/fpga; rm -f ../all.done; mkdir -p seeds
rec() {  # $1 seed
  s=$1
  cp output_files/MacG3.sta.rpt seeds/seed$s.sta.rpt; cp output_files/MacG3.fit.summary seeds/seed$s.fit.summary
  $Q/quartus_sta -t paths.tcl > seeds/seed$s.paths.log 2>&1; mv seeds/worst_paths.txt seeds/seed$s.worst_paths.txt; mv seeds/worst_full.txt seeds/seed$s.worst_full.txt
  su=$(grep -m1 "Worst-case setup slack" output_files/MacG3.sta.rpt | awk '{print $NF}'); ho=$(grep -m1 "Worst-case hold slack" output_files/MacG3.sta.rpt | awk '{print $NF}')
  cp output_files/MacG3.rbf seeds/MacG3_seed$s.rbf
  echo "seed $s setup $su hold $ho $(grep -i 'logic util' output_files/MacG3.fit.summary) rbf $(md5sum output_files/MacG3.rbf | cut -c1-8)" >> seeds/sweep.txt
}
sed -i "s/^set_global_assignment -name SEED .*/set_global_assignment -name SEED 9/" MacG3.qsf
$Q/quartus_sh --flow compile MacG3 > build_full.log 2>&1 || { echo "full compile error" >> seeds/sweep.txt; echo fail > ../all.done; exit 1; }
rec 9
for s in 1 2 5; do
  sed -i "s/^set_global_assignment -name SEED .*/set_global_assignment -name SEED $s/" MacG3.qsf
  $Q/quartus_fit MacG3 > seeds/seed$s.fit.log 2>&1 && $Q/quartus_asm MacG3 > seeds/seed$s.asm.log 2>&1 && $Q/quartus_sta MacG3 > seeds/seed$s.sta.log 2>&1 || { echo "seed $s tool error" >> seeds/sweep.txt; continue; }
  rec $s
done
sed -i "s/^set_global_assignment -name SEED .*/set_global_assignment -name SEED 9/" MacG3.qsf
echo done > ../all.done
