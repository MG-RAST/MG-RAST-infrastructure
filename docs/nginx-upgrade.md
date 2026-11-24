# nginx front ends: image upgrade on Docker 17.09

Applies to `mg-rast-nginx@.service` (container `mgrast_nginx`, VIP 140.221.76.250) and
`shock-nginx@.service` (container `shock_nginx`, VIP 140.221.76.245).

State after 2026-11-24: both run `nginx:1.30.8` (Debian image, id `sha256:77a4afeb99e0…`).
Before: `nginx:1.21` (1.21.4 on one host, 1.21.6 on the other, because the tag was pulled at different times).

## Why this is not a one-line change

1. **The hosts cannot pull current images.** Docker 17.09 fails with `missing signature key`
   on every image published in the OCI format. Images must be loaded by hand.
2. **Docker's default seccomp profile blocks current images.** libseccomp 2.3.1 on the hosts
   does not know the newer system calls, so they get "Operation not permitted" (Debian image:
   file checks fail; Alpine image: cannot write the pid file). The units therefore pass
   `--security-opt seccomp=${SERVICE_DIR}/config/services/nginx/seccomp-nginx.json`
   (config repo). That profile allows by default and denies mount, ptrace, kernel modules,
   kexec, bpf, keyctl, namespaces and similar.
3. **fleet 0.11.8 has no in-place update.** A unit change is destroy + submit + start, and
   fleet may place the unit on ANY machine. So the image must be on all fleet machines.
4. The Alpine image does not work with `services/nginx/nginx.conf` (`user www-data`).

## Procedure for the next version

On a machine with internet access (no Docker needed; needs curl, jq, go):

    curl -O https://raw.githubusercontent.com/moby/moby/master/contrib/download-frozen-image-v2.sh
    mkdir img && bash download-frozen-image-v2.sh img nginx:<version>
    tar -cf nginx-<version>.tar -C img .

Load on every fleet machine (regenerate the list with `fleetctl list-machines`):

    ssh core@<host> 'docker load' < nginx-<version>.tar

Test next to production on the host that runs the unit (spare ports, real config):

    docker run -d --name nginx_test -p 18080:80 -p 18443:443 \
      --security-opt seccomp=<profile> --security-opt no-new-privileges <same -v mounts> nginx:<version> [same command]
    curl -sk --resolve api.mg-rast.org:18443:127.0.0.1 https://api.mg-rast.org:18443/
    docker rm -f nginx_test

Then set `IMAGE=` in both units and redeploy, Shock first:

    fleetctl destroy shock-nginx@1.service && fleetctl start shock-nginx@1.service
    fleetctl start shock-nginx-certreload@1.service        # if it was destroyed
    fleetctl destroy certs_renewal@1.service mg-rast-nginx@1.service mg-rast-nginx@.service
    fleetctl submit mg-rast-nginx@.service && fleetctl start mg-rast-nginx@1.service
    fleetctl start certs_renewal@1.service                 # BindsTo nginx, must be started again

Observed 2026-11-24: Shock front end back in about 30 s; MG-RAST front end about 100 s
(the old container needed the full stop timeout). If a unit lands on a new host, run
`sudo arping -A -c 3 -I enp2s0f0 <VIP>` there.

## Certificates

`certificates.service` (global) pulls the certs repo daily on every host. `certs_renewal@1`
renews and reloads `mgrast_nginx` only. `shock-nginx-certreload@.service` (new, 2026-11-24)
reloads `shock_nginx` once a day so it no longer serves an outdated certificate.
