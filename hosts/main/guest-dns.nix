# DNS for guest access (compose/guest.yml): each guest vhost needs an A record
# at deSEC that points to the tailnet address of the node `guest`.
#
# Every hour, and on `systemctl start guest-dns`, this job asks caddy-guest
# for its site names (the ones in ./Caddyfile.guest), reads the tailnet
# address of ts-guest and writes the record <name>.DOMAIN where it differs.
# It does nothing while the guest stack is not running. It never deletes a
# record: remove the record of a dropped site at deSEC by hand.
#
# The token is the one ACME uses (secrets/acme-credentials.env.age).

{ config, pkgs, siteConfig, ... }:

let
  domain = siteConfig.acmeDomain;

  guestDns = pkgs.writeShellApplication {
    name = "guest-dns";
    runtimeInputs = [ config.virtualisation.docker.package pkgs.curl pkgs.jq ];
    text = ''
      api="https://desec.io/api/v1/domains/${domain}/rrsets/"
      auth="Authorization: Token $DESEC_TOKEN"

      running=$(docker ps -q --filter name='^ts-guest$' --filter name='^caddy-guest$' | wc -l)
      if [ "$running" -ne 2 ]; then
        echo "ts-guest and caddy-guest are not both running; nothing to do"
        exit 0
      fi
      if ! ip=$(docker exec ts-guest tailscale ip -4); then
        echo "ts-guest has no tailnet address yet; nothing to do" >&2
        exit 0
      fi

      want=$(docker exec caddy-guest caddy adapt --config /etc/caddy/Caddyfile \
        | jq -c --arg suffix ".${domain}" --arg ip "$ip" '
            [.apps.http.servers[].routes[].match[]?.host[]?]
            | unique
            | map(select(endswith($suffix)) | rtrimstr($suffix))
            | map({subname: ., type: "A", ttl: 3600, records: [$ip]})')

      have=$(curl -fsS --retry 5 --connect-timeout 5 --max-time 20 -H "$auth" "$api?type=A")
      change=$(jq -c --argjson have "$have" \
        'map(select(. as $w | any($have[]; .subname == $w.subname and .records == $w.records) | not))' <<<"$want")

      if [ "$change" != '[]' ]; then
        curl -fsS --retry 5 --connect-timeout 5 --max-time 20 -X PUT -H "$auth" \
          -H 'Content-Type: application/json' --data "$change" "$api" >/dev/null
        echo "wrote: $(jq -r 'map("\(.subname) -> \(.records[0])") | join(", ")' <<<"$change")"
      fi
    '';
  };
in

{
  systemd.services.guest-dns = {
    description = "Write the deSEC A records of the guest sites";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" "docker.service" ];
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.age.secrets.acme-credentials.path;
      ExecStart = "${guestDns}/bin/guest-dns";
    };
    unitConfig.OnFailure = [ "ntfy-infra-failure@guest-dns.service" ];
  };
  systemd.timers.guest-dns = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      RandomizedDelaySec = "10m";
    };
  };
}
