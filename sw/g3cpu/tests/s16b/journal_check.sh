#!/bin/sh
# jit/0270 bare-metal journal test (gen_journal_elf.py; docs/jit_j5.md section 37): run test/test_jrnl.elf with
# the testelf binary $1 (generic interpreter, JIT, or JIT lock-step build) in directory $2 (holds test/test_jrnl.cfg,
# test/test_jrnl.elf, test/nvram_test, video.x) and compare its JRNL lines with the stored journal $2/journal.golden
# (made once with the generic core: JRNL lines of a run). Extra env passes through (MACG3_JIT_HEAT, MACG3_LOCKSTEP...).
#   sh journal_check.sh BIN DIR [TAG]      -> "journal TAG: PASS (n entries)" or FAIL with the first differences
LOGD=${LOGD:-/media/fat/macg3/s16b/r/jrnl}; mkdir -p $LOGD
BIN=$1; DIR=$2; TAG=${3:-$(basename $BIN)}
cd "$DIR" || exit 2
OUT=$LOGD/jrnl_$TAG.log
timeout 120 "$BIN" --headless test/test_jrnl.cfg > $OUT 2>&1; rc=$?
grep -a '^JRNL' $OUT > $LOGD/jrnl_$TAG.txt
n=$(wc -l < $LOGD/jrnl_$TAG.txt)
if [ $rc = 0 ] && cmp -s journal.golden $LOGD/jrnl_$TAG.txt; then
  echo "journal $TAG: PASS ($n entries)"
else
  echo "journal $TAG: FAIL rc=$rc ($n entries)"; diff journal.golden $LOGD/jrnl_$TAG.txt | head -20
  grep -a "LOCKSTEP\] MISMATCH\|MISMATCH " $OUT | head -5
  exit 1
fi
