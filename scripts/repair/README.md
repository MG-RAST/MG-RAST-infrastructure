# Subrange full repair (Cassandra 3.11, `mgrast_abundance`)

Why subrange: in 3.11, a full repair that is not a subrange repair (`nodetool repair -pr -full`) still
anticompacts afterwards. Every replica rewrites each SSTable that touches a repaired range, and with STCS that
is nearly the whole table. On bw16 (.12) this was an ~830 GB disk swing plus ~9.5 h, after the .71 repair
(2026-10-28..30). A subrange repair (`-full -st <s> -et <e>`) skips anticompaction entirely:
.68 and .72 showed no anticompaction on any node, and bw16 free space stayed flat.

| node | method | ranges | time | after |
|---|---|---|---|---|
| .71 | `-pr -full` | 256 | 46.3 h | ~9.5 h anticompaction on bw16, low point 443 GB free |
| .68 | subrange | 256 | 30.8 h | none |
| .72 | subrange | 256 | 21.7 h | none |

## Files

- `subrepair.sh`: driver. Runs **inside** the `cassandra-simple` container of one node, over
  `/tmp/subrepair/ranges.txt` (that node's primary ranges). One range at a time. Writes
  `log.txt`, `done.txt` and `fail.<i>.out`. **Resumable**: completed ranges are skipped on restart.
  It stops after the current range if `/tmp/subrepair/STOP` exists.
- `subrepair_watch.sh <ip>`: workstation-side monitor, polling every 10 min. Aborts (STOP file, then
  `nodetool stop VALIDATION`) if bw16 < 400 GB free, any node < 300 GB, health is not 14/14, or 5 ranges fail.
- `subrepair_chain.sh`: runs the nodes one after another (default order: ascending overlap with bw16,
  bw16 last). For each node it runs pre-flight, takes the primary ranges from `describering`
  (`endpoints[0]`, splitting the wrap-around range), starts the driver, watches it, and checks
  `END done=N/N` with 0 failures. Any problem stops the chain and sends a mail.
  Re-running it skips completed nodes and resumes a partial node.

## Operating

```bash
# start (needs the forwarded ssh agent, so run it from a live login session)
cd scripts/repair && (setsid nohup ./subrepair_chain.sh >/dev/null 2>&1 </dev/null &)
tail -f ~/.cassandra_subrepair_chain.log
touch ~/.cassandra_subrepair_chain.STOP      # finish the current node, then stop the chain
# stop the current node now (it can be resumed later):
ssh core@<ip> 'sudo docker exec cassandra-simple touch /tmp/subrepair/STOP'
```

If the workstation session (and so the agent) goes away, the driver keeps running in the container. Only the
monitoring stops. Re-run the chain to pick up where it left off.

Checking a node: `sudo docker exec cassandra-simple tail /tmp/subrepair/log.txt`. The last line is
`END done=N/N` when the node is finished.
