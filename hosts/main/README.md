# homeserver: operation

First install: [`DEPLOY.md`](../../DEPLOY.md). Loss and rollback:
[`RECOVERY.md`](../../RECOVERY.md). The clone on this host is `~/server_config`.

## Services

`https://home.DOMAIN` links to all of them: `seafile`, `vaultwarden`,
`joplin`, `homeassistant`, `navidrome`, `lidarr`, `slskd`, `portainer`, `wud`,
`ntfy`, `grafana` and `adguard`, each at `<name>.DOMAIN`. Fluidd is on
backupserver (`hosts/backup/README.md`).

## Accounts

Authelia at `https://auth.DOMAIN` holds the accounts. Which app uses it, and
which group may open it, is in `authelia.nix`. Navidrome, Home Assistant,
Joplin and ntfy have their own logins: their phone and desktop clients cannot
pass a login page.

Add a user (groups: `seafile`, `vaultwarden`; `admins` for everything):

```bash
sudo authelia-add-user <username> <email> "<display name>" [group...]
```

The user then opens `https://auth.DOMAIN` and selects "Reset password?".
Authelia sends no email: it writes the message with the link to a file. Read
it with `sudo cat /var/lib/authelia-main/notification.txt` and send the link
to that person. Each new request replaces the file. A forgotten password
goes the same way.

To change groups or remove a user, edit `/var/lib/authelia-main/users.yml`;
Authelia reloads it. A guest also needs the shares from "Guest access" below.

When Authelia is down, each app still has a local admin login.

## Guest access

Guests never get a share of `homeserver`. The tailnet node `guest`
(`compose/guest.yml`) serves only the sites in `Caddyfile.guest`: `auth`,
`navidrome`, `seafile`, `homeassistant` and `vaultwarden`. A guest opens
`https://<name>.DOMAIN` like you do. A guest reaches the login page of each
of these sites; the accounts decide who can use which one.

First start:

1. In the Tailscale access policy, add `tag:guests` to `tagOwners` and this
   grant:

   ```json
   { "src": ["autogroup:shared"], "dst": ["tag:guests"], "ip": ["tcp:443"] }
   ```

2. In the admin console, make an OAuth client with the scope `auth_keys`
   (write) and the tag `tag:guests`. Put its secret in `.env` as
   `TS_GUEST_OAUTH_SECRET`. The secret does not expire.
3. `docker compose --env-file .env -f compose/guest.yml up -d`
4. `sudo systemctl start guest-dns` writes the A record of each guest site
   at deSEC (`guest-dns.nix`; it also runs every hour). From then on those
   names go through the guest node for every device, yours too.

Add a guest: share the machine `guest` in the admin console; the guest
accepts one invite. Then add the guest in Authelia ("Accounts" above) with
the groups for Seafile and Vaultwarden. Navidrome and Home Assistant need an
account in the app.

Add a site: add a block in `Caddyfile.guest`, then run
`docker restart caddy-guest` and `sudo systemctl start guest-dns`. Remove a
site: remove its block, restart, and delete its A record at deSEC by hand;
`guest-dns` never deletes one.

After `up -d` recreates the `ts-guest` container, run it again with
`--force-recreate caddy-guest`.

## Energy data

`p1-collector` on backupserver (`~/p1-collector`, not in this repository)
reads the smart meter and writes to the `timescaledb` container here, at
port 5432 of this host's tailnet address (`tailscale serve status`). Grafana shows it in "P1 Smart Meter"; change it in
`dashboards/p1-energy.json`, not in the UI.

## Daily schedule

| Time | Job |
|---|---|
| 03:00 | The restic job (`restic-backups-main.timer`) |
| 04:30 | `nixos-upgrade`, only after the restic job succeeds |
| 05:30 | `compose-update`: applies the image tags that changed in the repository |
| 1st of the month, 12:00 | `restic-check-deep`: reads 10% of the repository |

## Update a container

WUD reports a new version on `home-updates`, for the containers on main and on
backupserver. For a minor or patch version, a
GitHub workflow commits the new tag and `compose-update` applies it at 05:30
(on backupserver at 06:30).
To apply it immediately, run `sudo systemctl start compose-update.service`.
The job changes a stack only when an `image:` line of its file changed.

A major version stays manual. Change the tag in `compose/<service>.yml`,
commit and push. Then, on main:

```bash
cd ~/server_config && git pull --ff-only && cd hosts/main
docker compose --env-file .env -f compose/<service>.yml pull
docker compose --env-file .env -f compose/<service>.yml up -d
```

Never run `down` or add `--remove-orphans`: all stacks share the Compose
project `compose`, so the other stacks count as orphans.

Read the release notes before a major version. Postgres cannot open the data
of an older major (dump and restore). Seafile majors change the configuration.

## Backups

```bash
systemctl list-timers restic-backups-main
sudo systemctl start restic-backups-main.service
sudo journalctl -u restic-backups-main.service
```

One snapshot holds the Docker volumes, the Seafile data and the AdGuard Home
state. Retention is 7 daily, 4 weekly and 6 monthly snapshots.

## Alerts

All alerts go to ntfy at `https://ntfy.DOMAIN`. There is no login: the server
is reachable from the tailnet only. Subscribe the phone to these topics:

| Topic | Source |
|---|---|
| `home-backup` | restic: success (silent), failure, monthly check |
| `home-smart` | smartd on both hosts, mdadm, `btrfs-data-check`, Prometheus disk rules |
| `home-updates` | WUD, `compose-update` |
| `home-infra` | Prometheus rules, `tailscale-healthcheck` on both hosts, and the Pi's upgrade, mount and drive checks |

Local services post to `http://127.0.0.1:8085`. The Pi reads the base URL
from its `/etc/ntfy/url`.

## DNS (AdGuard Home)

- **Tailnet devices:** in the Tailscale admin console, under DNS, set the
  global nameserver to the address from `tailscale ip -4` on main.
- **LAN devices:** let the router's DHCP give out main's LAN address as DNS.

Check with `dig doubleclick.net @<main-ip>`: the answer is `0.0.0.0`. If a
site breaks, the AdGuard query log shows the blocked name.

## sudo rejects the password

`users.mutableUsers` is on, so `operator-password.age` applies only when the
account is created. If `passwd -S operator` shows `L`, set the password once
from the secret (operator is in the `docker` group):

```bash
docker run --rm --privileged --pid=host alpine:3 nsenter -t 1 -m -u -i -n \
  /run/current-system/sw/bin/sh -c 'export PATH=/run/current-system/sw/bin;
  usermod -p "$(cat /run/agenix/operator-password)" operator'
```

Change it later with `passwd`.

## Replacing a disk

With one dead disk:

- `/` continues degraded, and mdadm alerts on `home-smart`.
- `/mnt/data` continues degraded until the next reboot. After a reboot it
  does not mount, so Docker and the backups stay down. SSH and Tailscale
  still work.

Put the new disk in the same bay. `sdX` is the new disk and `N` is its bay
number plus 1:

```bash
# 1. If /mnt/data is not mounted, mount it degraded for the rebuild
sudo mount -o degraded,compress=zstd:3,noatime,subvol=@data /dev/disk/by-label/data /mnt/data

# 2. Copy the partition table from a healthy disk, give it new GUIDs
sudo sgdisk --replicate=/dev/sdX /dev/sdHEALTHY && sudo sgdisk -G /dev/sdX
sudo sgdisk -c 1:bootN -c 2:osN -c 3:dataN /dev/sdX

# 3. ESP
sudo mkfs.vfat -F 32 /dev/disk/by-partlabel/bootN

# 4. OS array
sudo mdadm /dev/md/os --add /dev/disk/by-partlabel/osN

# 5. Data array (devid of the missing disk: `btrfs filesystem show /mnt/data`)
sudo btrfs replace start -B <missing-devid> /dev/disk/by-partlabel/dataN /mnt/data
# Fold back the single-copy chunks written while degraded
sudo btrfs balance start -dconvert=raid1,soft -mconvert=raid1c3,soft /mnt/data

# 6. Put the new by-id path into diskIds in disko.nix, commit, and rebuild.
#    The rebuild installs GRUB on the new ESP.
sudo nixos-rebuild switch --flake .#main
```
