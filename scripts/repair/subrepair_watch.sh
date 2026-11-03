#!/bin/bash
# Watch the subrange repair driver on $T. Stops it (STOP file + nodetool stop VALIDATION)
# if bw16 (.12) < 400 GB free, any other node < 300 GB, or health < 14.
T=${1:-140.221.76.68}
NODES="70 71 72 73 74 76 77 81 67 11 12 13 68 69"
X="sudo docker exec cassandra-simple"
stopit() {
  echo "ABORT: $1"
  ssh -n -o BatchMode=yes core@$T "$X touch /tmp/subrepair/STOP; $X nodetool stop VALIDATION" 2>&1
}
first=1
while :; do
  if [ $first = 1 ]; then sleep 150; first=0; else sleep 600; fi
  L=$(ssh -n -o BatchMode=yes core@$T "$X sh -c 'tail -1 /tmp/subrepair/log.txt; wc -l < /tmp/subrepair/done.txt; grep -c \" rc=\" /tmp/subrepair/log.txt; grep -c \" rc=[1-9]\" /tmp/subrepair/log.txt; ls /tmp/subrepair/fail.* 2>/dev/null | wc -l; head -1 /tmp/subrepair/log.txt'" 2>&1)
  last=$(sed -n 1p <<<"$L"); done_n=$(sed -n 2p <<<"$L"); tried=$(sed -n 3p <<<"$L"); rcfail=$(sed -n 4p <<<"$L"); failfiles=$(sed -n 5p <<<"$L")
  minfree=999999; minnode=; bw16=; ac=
  for ip in $NODES; do
    o=$(ssh -n -o BatchMode=yes -o ConnectTimeout=8 core@140.221.76.$ip "df -BG --output=avail /media/ephemeral | tail -1 | tr -dc 0-9; echo; $X nodetool compactionstats 2>/dev/null | grep -c -i anticompaction" 2>/dev/null)
    f=$(sed -n 1p <<<"$o"); a=$(sed -n 2p <<<"$o")
    [ -z "$f" ] && { f=0; }
    [ "${a:-0}" -gt 0 ] && ac="$ac .$ip"
    [ "$ip" = 12 ] && bw16=$f
    [ "$f" -lt "$minfree" ] && { minfree=$f; minnode=.$ip; }
  done
  h=$(tail -1 ~/.cassandra_health.log | grep -oE "[0-9]+/14" | head -1)
  echo "$(date -u +%m-%dT%H:%MZ) done=$done_n tried=$tried fail=$rcfail/$failfiles bw16free=${bw16}G minfree=${minfree}G($minnode) anticompaction=[${ac# }] health=$h | $last"
  if grep -q " END " <<<"$last"; then echo "DRIVER ENDED"; exit 0; fi
  if grep -q "STOPPED" <<<"$last"; then echo "DRIVER STOPPED"; exit 0; fi
  [ -n "$bw16" ] && [ "$bw16" -lt 400 ] && { stopit "bw16 free ${bw16}G < 400G"; exit 2; }
  [ "$minfree" -lt 300 ] && { stopit "$minnode free ${minfree}G < 300G"; exit 2; }
  [ -n "$h" ] && [ "$h" != "14/14" ] && { stopit "health $h"; exit 2; }
  [ "${rcfail:-0}" -ge 5 ] && { stopit "$rcfail ranges failed"; exit 2; }
done
