#!/bin/bash
# Chain subrange full repairs (mgrast_abundance) over Cassandra nodes, one at a time.
# For each node: pre-flight -> extract its primary ranges -> start subrepair.sh inside its
# cassandra-simple container -> watch with subrepair_watch.sh -> verify END done=N/N.
# Stops the chain (and mails) on any failure. Resumable: re-running skips nodes whose
# driver log already ends with "END done=N/N", and resumes a partial node (driver skips done ranges).
#
#   touch $STOPFILE    -> finish the current node, then stop
#   log                -> $LOG
# Needs ssh to core@<node> (forwarded agent) and `mail` on the workstation.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
NODES=${CHAIN_NODES:-"77 13 74 11 69 76 70 81 73 67 12"}   # ascending bw16 overlap; bw16 (.12) last
PFX=140.221.76.
ALL="70 71 72 73 74 76 77 81 67 11 12 13 68 69"
LOG=${CHAIN_LOG:-$HOME/.cassandra_subrepair_chain.log}
STOPFILE=${CHAIN_STOPFILE:-$HOME/.cassandra_subrepair_chain.STOP}
TO=${CHAIN_MAILTO:-$(id -un)}
WORK=$(mktemp -d)
X="sudo docker exec cassandra-simple"
SSH="ssh -n -o BatchMode=yes -o ConnectTimeout=10"

log()  { echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG"; }
mailx(){ printf "%b\n" "$2" | mail -s "[cassandra repair] $1" "$TO" 2>/dev/null || log "mail failed: $1"; }
die()  { log "CHAIN STOPPED: $*"; mailx "CHAIN STOPPED: $1" "$*\n\nlog: $LOG\n$(tail -25 "$LOG")"; exit 1; }

node_state() {   # prints: none | done N | partial D/N | running
  $SSH core@$PFX$1 "$X sh -c 'if pgrep -f "[s]ubrepair[.]sh" >/dev/null; then echo running; elif [ -f /tmp/subrepair/log.txt ]; then l=\$(tail -1 /tmp/subrepair/log.txt); case \"\$l\" in *END*) echo done \$(echo \$l | sed \"s/.*done=//\");; *) echo partial \$(wc -l < /tmp/subrepair/done.txt)/\$(wc -l < /tmp/subrepair/ranges.txt);; esac; else echo none; fi'" 2>/dev/null
}

preflight() {
  local n=$1 h st
  h=$(tail -1 ~/.cassandra_health.log 2>/dev/null | grep -oE "[0-9]+/14" | head -1)
  [ "$h" = "14/14" ] || return 1
  st=$($SSH core@$PFX$n "$X nodetool status mgrast_abundance" 2>/dev/null)
  [ "$(grep -cE '^UN' <<<"$st")" = 14 ] || { log "pre-flight .$n: UN != 14"; return 1; }
  [ "$(grep -cE '^D[NLJM]' <<<"$st")" = 0 ] || { log "pre-flight .$n: down node"; return 1; }
  for ip in $ALL; do
    [ "$(node_state $ip)" = running ] && { log "pre-flight .$n: a driver is still running on .$ip"; return 1; }
  done
  return 0
}

extract_ranges() {   # writes $WORK/ranges-$1.txt from describering, primary = endpoints[0]
  local n=$1
  $SSH core@$PFX$n "$X nodetool describering mgrast_abundance" > "$WORK/dr-$n.txt" 2>&1 || return 1
  python3 -I - "$WORK/dr-$n.txt" "$PFX$n" > "$WORK/ranges-$n.txt" <<'EOF'
import sys,re
MIN=-2**63; MAX=2**63-1; out=[]
for m in re.finditer(r'start_token:(-?\d+), end_token:(-?\d+), endpoints:\[([^\]]*)\]',open(sys.argv[1]).read()):
    s,e=int(m.group(1)),int(m.group(2)); eps=[x.strip() for x in m.group(3).split(',')]
    if eps[0]!=sys.argv[2]: continue
    if s<e: out.append((s,e))
    else: out.append((s,MAX)); out.append((MIN,e))
for s,e in sorted(set(out)): print(s,e)
EOF
  [ -s "$WORK/ranges-$n.txt" ]
}

start_driver() {   # fresh install, or resume if the node already has the same ranges
  local n=$1 h=$PFX$1
  scp -q -o BatchMode=yes "$HERE/subrepair.sh" core@$h:/tmp/subrepair.sh || return 1
  scp -q -o BatchMode=yes "$WORK/ranges-$n.txt" core@$h:/tmp/subrepair.ranges || return 1
  $SSH core@$h "
    $X mkdir -p /tmp/subrepair
    if $X test -f /tmp/subrepair/ranges.txt; then
      sudo docker cp /tmp/subrepair.ranges cassandra-simple:/tmp/subrepair/ranges.new
      $X cmp -s /tmp/subrepair/ranges.txt /tmp/subrepair/ranges.new || { echo RANGES-DIFFER; exit 2; }
      $X rm -f /tmp/subrepair/ranges.new /tmp/subrepair/STOP
    else
      sudo docker cp /tmp/subrepair.ranges cassandra-simple:/tmp/subrepair/ranges.txt
    fi
    sudo docker cp /tmp/subrepair.sh cassandra-simple:/tmp/subrepair/subrepair.sh
    $X chmod +x /tmp/subrepair/subrepair.sh
    sudo docker exec -d cassandra-simple sh -c 'nohup /tmp/subrepair/subrepair.sh >/dev/null 2>&1'
  " 2>&1
}

log "CHAIN START nodes: $NODES (pid $$)"
mailx "chain started" "Subrange repair chain started on $(hostname) pid $$.\nOrder: $NODES\nStop after current node: touch $STOPFILE\nLog: $LOG"
for n in $NODES; do
  [ -e "$STOPFILE" ] && die "stop file present before .$n" "stop file $STOPFILE present; not starting .$n"
  s=$(node_state $n)
  case "$s" in
    "done "*) t=${s#done }; [ "${t%/*}" = "${t#*/}" ] && { log ".$n already complete ($t), skipping"; continue; } ;;
    running) die ".$n driver already running" "a driver is already running on .$n; investigate before re-running the chain" ;;
  esac
  for try in 1 2 3; do preflight $n && break; log "pre-flight .$n failed (try $try), waiting 10 min"; sleep 600; done
  preflight $n || die "pre-flight failed for .$n" "pre-flight failed 3 times for .$n"
  extract_ranges $n || die "range extraction failed for .$n" "describering/extract failed for .$n"
  log ".$n: $(wc -l < "$WORK/ranges-$n.txt") primary ranges; state before start: ${s:-unknown}"
  out=$(start_driver $n); rc=$?
  [ $rc -eq 0 ] || die "could not start .$n" "start_driver .$n rc=$rc: $out"
  sleep 10
  [ "$(node_state $n)" = running ] || die ".$n driver not running after start" "driver did not start on .$n: $out"
  t0=$(date +%s)
  log ".$n: driver started; watching"
  "$HERE/subrepair_watch.sh" "$PFX$n" >> "$LOG" 2>&1; wrc=$?
  s=$(node_state $n); hrs=$(( ($(date +%s)-t0)/3600 ))
  fails=$($SSH core@$PFX$n "$X sh -c 'ls /tmp/subrepair/fail.* 2>/dev/null | wc -l'" 2>/dev/null)
  case "$s" in
    "done "*) t=${s#done }
      if [ "${t%/*}" = "${t#*/}" ] && [ "${fails:-1}" = 0 ]; then
        log ".$n COMPLETE $t in ~${hrs}h"
        mailx ".$n complete ($t, ~${hrs}h)" "Node 140.221.76.$n repaired: $t ranges, 0 failures, ~${hrs}h.\nNext: $(echo $NODES | sed "s/.*\b$n\b *//")"
      else
        die ".$n ended incomplete ($t, $fails failed ranges)" ".$n ended with $t done and $fails failed ranges (watch rc=$wrc). Failed range outputs: /tmp/subrepair/fail.* in its container."
      fi ;;
    *) die ".$n not complete (state: $s, watch rc=$wrc)" "watcher exited rc=$wrc; node state '$s'. If the watcher aborted for disk/health, the driver was told to STOP after the current range." ;;
  esac
done
log "CHAIN COMPLETE"
mailx "CHAIN COMPLETE" "All nodes in the chain are repaired: $NODES\n\n$(grep -E 'COMPLETE' "$LOG")"
rm -rf "$WORK"
