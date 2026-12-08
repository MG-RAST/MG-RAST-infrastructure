# MongoDB 4.4 replica set for the new Shock (`shock44`)

**Status: deployed 2026-12-08.** Three members running, set initiated, users created, a copy of the
production ShockDB dump of 2026-12-08 restored as a replication test. Shock does NOT use this set yet
(cutover, step 7, is not done; the data must be dumped and restored again at cutover).

## Why

The new Shock needs MongoDB 4.4 or newer. Production runs 3.6.23 (replica set `shock`, port 28017,
on bio-worker7/8/10/13). That set is shared with the legacy Shock on britain and stays as it is,
also as the rollback. The new Shock on brexit gets its own replica set.

- The Mongo hosts (Xeon E5620) have no AVX, so 4.4 is the newest MongoDB that runs there.
- The current Shock (hotfix4, mgo driver) also works on 4.4 (tested by the Shock developers on
  3.6 to 5.0), so both Shock versions can use the new set.
- 4.4 is end of life. This is an interim step until there is hardware with AVX.

## Layout

| | new set | existing 3.6 sets (unchanged) |
|---|---|---|
| units | `mongodb44-replica@N`, `mongodb44-replica-backup@N` | `mongodb-replica@N.shock`, `…@N.awe` + sidekicks |
| container | `mongodb44-replica` | `mongodb-replica` |
| port | 29017 | 28017 (shock), 27017 (awe) |
| data dir | `/media/ephemeral/mongodb44-data` | `/media/ephemeral/mongodb-<channel>` |
| config | config repo `services/mongod44/` | `services/mongod/` |
| set name | `shock44` | `shock`, `awe` |
| members | bio-worker1 (.66), bio-worker5 (.71), bio-worker17 (.13) | bio-worker7/8/10/13 (shock) |
| image | `mongo:4.4` (4.4.30, id `0010f63d2695`), loaded by hand | `mongo:3.6` |

Three members, all voting: the set keeps a primary when one host is down. Clients connect with the
member list (`140.221.76.66:29017,140.221.76.71:29017,140.221.76.13:29017`), not a floating IP.
Membership is static; there is no unit that adds or removes members.

The three hosts were chosen for free memory (61, 44 and 42 GB available on 2026-12-08); the 3.6
secondaries bio-worker10 and 13 had only 16 and 10 GB. None of the three runs a 3.6 member; bio-worker5
and 17 run Cassandra. mongod 4.4 is limited to 8 GB of WiredTiger
cache (`CACHE_GB` in the unit); ShockDB is about 20 GB on disk.

## Deployment record (2026-12-08)

- Image `mongo:4.4` loaded on the three hosts, `rclone/rclone:1.68.2` (id `fe8a927bc37b`) too
  (tar: `~/tmp/rclone-img/rclone-1.68.2.tar`, built like the mongo tar).
- Unit test on bio-worker1: start, `systemctl stop` in 3 s with a clean shutdown in the journal, restart.
- rclone tested from bio-worker1 against `s3://mgrast/backup/mongodb/shock44/`: upload, list,
  retention delete, cleanup.
- Restore rehearsal before deployment (single 4.4 member, bio-worker5): 10,644,692 documents,
  0 failures, 54 min (35 min data, 19.5 min for the 30 indexes on Nodes).
- `mongodump`/`mongorestore` must be started with `--entrypoint <tool>`: the image's entrypoint runs
  every `mongo*` command as uid 999, which cannot read a root-only `--config` file.

Still open:

- [ ] Cutover (step 7).

## Steps

### 1. Image on the three hosts

Docker 17.09 cannot pull the image (`missing signature key`). The tar was built on the workstation
with the OCI-capable copy of moby's frozen-image script and is kept at `~/tmp/mongo44-img/mongo-4.4.tar`:

```bash
bash ~/tmp/nginx-img/tool/dfi-master.sh ~/tmp/mongo44-img/img mongo:4.4     # only to rebuild the tar
for ip in 140.221.76.66 140.221.76.71 140.221.76.13; do
  ssh core@$ip 'docker load' < ~/tmp/mongo44-img/mongo-4.4.tar
  ssh core@$ip 'docker images --format "{{.Repository}}:{{.Tag}} {{.ID}}" mongo:4.4'   # expect 0010f63d2695
done
```

No seccomp profile is needed for this image (tested on bio-worker5). Load `rclone/rclone:1.68.2` the same way.

### 2. Secrets (config repo only)

```bash
cd config/services/mongod44
cp ../../../MG-RAST-infrastructure/docs/mongod44.env.example mongod44.env      # fill in new values; letters and digits only for passwords
openssl rand -base64 756 > key-file
git add mongod44.env key-file && git commit && git push
```

Do not reuse the 3.6 passwords or keyfile. `docs/mongod44.env.example` in this repo is the
redacted version.

### 3. Start the members

```bash
fleetctl submit mongodb44-replica@.service mongodb44-replica-backup@.service
fleetctl start mongodb44-replica@{1..3}.service
fleetctl list-units | grep mongodb44
```

### 4. Initiate the set and create the users (once)

On one of the three hosts:

```bash
sudo bash /media/ephemeral/mongodb44/config/services/mongod44/init_replset.sh \
     /media/ephemeral/mongodb44/config/services/mongod44/mongod44.env
```

### 5. Load the data

Restore a dump of the 3.6 `ShockDB` with `mongorestore` 100.x from the `mongo:4.4` image (not the
3.6 tool), through the replica set URI in a root-only `--config` file:

```bash
docker run -d --name mongodb44-restore --network host -v $W:/r:ro --entrypoint mongorestore mongo:4.4 \
  --config=/r/restore.yaml --gzip --archive=/r/<dump>.archive.gz --nsInclude "ShockDB.*"
```
 Dump: `mongodump` 3.6 `--gzip --archive` from a 3.6 secondary. mongodump 3.6 only takes
the password from a real terminal.

### 6. Backup

```bash
fleetctl start mongodb44-replica-backup@1.service     # one instance only
journalctl -u mongodb44-replica-backup@1 -f
```

One dump per day to `s3://$S3_BUCKET/$S3_PREFIX/`, copies older than `BACKUP_RETENTION_DAYS` are
deleted, the newest dump is also kept in `/media/ephemeral/mongodb44-backup`.

### 7. Cutover (not planned yet)

What has to point at the new set: Shock's `shockd-mgrast.conf` on brexit (`hosts=`, database, user),
the API's `Conf.pm` (Shock database entry), `services/shock-server/backup/shock_mongo_priority_dump.sh`,
and the logstash rule that matches `^mongodb-replica`.

## Not copied from the 3.6 units, on purpose

- Deleting `journal/`, `mongod.lock` and `local.*` before every start.
- `bash -c "…; mongod …"` without `exec`: `docker stop` then ends in SIGKILL and an unclean shutdown.
- `docker pull` in `ExecStartPre` (it fails on Docker 17.09 and would block the start).
- The add-users step with a standalone mongod on every start.
- The `-update` unit that adds and removes members from etcd keys, and the floating IP.
- The backup that uploads the dump to Shock (the 3.6 backup script was switched to S3 on 2026-12-08 as well).
