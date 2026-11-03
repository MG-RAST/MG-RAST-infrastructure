#!/bin/sh
# Subrange full repair driver. Runs INSIDE the cassandra-simple container.
#   /tmp/subrepair/ranges.txt : "start end" per line (this node's primary ranges)
#   /tmp/subrepair/done.txt   : ranges finished OK (resume skips them)
#   /tmp/subrepair/log.txt    : one line per range: ts idx/total rc secs start end
#   /tmp/subrepair/STOP       : touch to stop after the current range
# Subrange (-st/-et) repairs are non-incremental and skip anticompaction in 3.11.
KS=mgrast_abundance
W=/tmp/subrepair
mkdir -p $W; touch $W/done.txt
total=$(wc -l < $W/ranges.txt)
echo "$(date -u +%FT%TZ) START total=$total done=$(wc -l < $W/done.txt)" >> $W/log.txt
i=0
while read s e; do
  i=$((i+1))
  grep -qx "$s $e" $W/done.txt && continue
  if [ -e $W/STOP ]; then echo "$(date -u +%FT%TZ) STOPPED before $i/$total" >> $W/log.txt; exit 3; fi
  t0=$(date +%s)
  nodetool repair -full -st "$s" -et "$e" $KS > $W/last.out 2>&1
  rc=$?
  t1=$(date +%s)
  echo "$(date -u +%FT%TZ) $i/$total rc=$rc secs=$((t1-t0)) $s $e" >> $W/log.txt
  if [ $rc -eq 0 ] && grep -q "Repair completed successfully" $W/last.out; then
    echo "$s $e" >> $W/done.txt
  else
    cp $W/last.out $W/fail.$i.out
  fi
done < $W/ranges.txt
echo "$(date -u +%FT%TZ) END done=$(wc -l < $W/done.txt)/$total" >> $W/log.txt
