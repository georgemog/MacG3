#!/bin/sh
# jit/0270 comparator self-test: a JIT lock-step testelf ($1, built with LOCKSTEP=1) runs the journal ELF
# (journal_check.sh's directory $2) once per corrupted field; each run must stop with exit 97 and a MISMATCH line
# naming that field. MACG3_LS_CORRUPT = field@n (jitc_lockstep.cc): the n-th checked block's result is changed.
LOGD=${LOGD:-/media/fat/macg3/s16b/r/jrnl}; mkdir -p $LOGD
BIN=$1; DIR=$2; N=${N:-30}; cd "$DIR" || exit 2
fail=0
for f in "1 gpr5" "2 cr" "3 xer" "4 fpr1" "5 msr" "6 lr" "7 mem"; do
  set -- $f
  MACG3_LS_CORRUPT=$1@$N timeout 120 "$BIN" --headless test/test_jrnl.cfg > $LOGD/lsst_$1.log 2>&1; rc=$?
  if [ $rc = 97 ] && grep -aq "^MISMATCH $2" $LOGD/lsst_$1.log; then
    echo "selftest $2: reported ($(grep -a "^MISMATCH $2" $LOGD/lsst_$1.log | head -1))"
  else
    echo "selftest $2: NOT reported (rc $rc)"; grep -a "MISMATCH\|self-test" $LOGD/lsst_$1.log | head -3; fail=$((fail+1))
  fi
done
MACG3_LS_CORRUPT=0 timeout 120 "$BIN" --headless test/test_jrnl.cfg > $LOGD/lsst_0.log 2>&1; rc=$?
echo "selftest none: rc $rc ($(grep -a 'summary' $LOGD/lsst_0.log))"; [ $rc = 0 ] || fail=$((fail+1))
echo "selftest: $fail failed"; exit $fail
