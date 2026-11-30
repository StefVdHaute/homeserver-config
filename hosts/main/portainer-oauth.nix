# Portainer's login through Authelia (./authelia.nix). Portainer
# keeps its auth settings in its own database, so a oneshot sets them through
# Portainer's API on every rebuild and daily (re-applies after a data reset).
#
# Authelia lets only the group `admins` through.
# Portainer creates such a user on the first login as a standard user; make
# it an administrator once, as the local `admin`.

{ config, lib, pkgs, siteConfig, ... }:

let
  domain = siteConfig.acmeDomain;
  idp = "https://auth.${domain}/api/oidc";
  # The local admin that compose/portainer.yml creates.
  adminUser = "admin";

  oauthSettings = {
    ClientID = "portainer";
    AuthorizationURI = "${idp}/authorization";
    AccessTokenURI = "${idp}/token";
    ResourceURI = "${idp}/userinfo";
    RedirectURI = "https://portainer.${domain}";
    UserIdentifier = "preferred_username";
    # Space-separated: Portainer pastes this into the login URL unchanged.
    Scopes = "openid email profile";
    OAuthAutoCreateUsers = true;
    SSO = false;
    LogoutURI = "";
    AuthStyle = 1;                 # client_secret_post
  };

  applyPortainerOauth = pkgs.writeShellApplication {
    name = "portainer-oauth";
    runtimeInputs = [ pkgs.curl pkgs.jq config.virtualisation.docker.package ];
    text = ''
      # Portainer only listens on the Docker proxy network.
      ip=""
      for _ in $(seq 1 24); do
        ip=$(docker inspect -f '{{with index .NetworkSettings.Networks "proxy"}}{{.IPAddress}}{{end}}' portainer 2>/dev/null || true)
        if [ -n "$ip" ] && curl -sf -o /dev/null "http://$ip:9000/api/system/status"; then break; fi
        ip=""; sleep 5
      done
      if [ -z "$ip" ]; then
        echo "portainer not reachable; is the container running?" >&2
        exit 1
      fi
      api="http://$ip:9000/api"

      jwt=$(jq -n --arg u ${lib.escapeShellArg adminUser} \
              --rawfile p ${config.age.secrets.portainer-admin-password.path} \
              '{username: $u, password: $p}' \
            | curl -sf -X POST "$api/auth" -H 'Content-Type: application/json' --data @- \
            | jq -r .jwt)

      jq -n --argjson s ${lib.escapeShellArg (builtins.toJSON oauthSettings)} \
            --rawfile secret ${config.age.secrets.portainer-oidc-secret.path} \
            '{AuthenticationMethod: 3, OAuthSettings: ($s + {ClientSecret: $secret})}' \
        | curl -sf -X PUT "$api/settings" \
            -H "Authorization: Bearer $jwt" -H 'Content-Type: application/json' --data @- \
        | jq -c '{AuthenticationMethod, Scopes: .OAuthSettings.Scopes, RedirectURI: .OAuthSettings.RedirectURI}'

      # The Pi's Docker host, through compose/portainer-agent.yml there.
      # Portainer keeps environments in its database: this adds the one that
      # is missing, and never changes or removes one.
      if ! curl -sf "$api/endpoints" -H "Authorization: Bearer $jwt" \
          | jq -e 'any(.[]; .Name == "backupserver")' >/dev/null; then
        curl -sf -X POST "$api/endpoints" -H "Authorization: Bearer $jwt" \
            -F Name=backupserver -F EndpointCreationType=2 -F URL=tcp://backupserver:9001 \
            -F TLS=true -F TLSSkipVerify=true -F TLSSkipClientVerify=true \
          | jq -c '{added: .Name, URL}'
      fi
    '';
  };
in
{
  age.secrets = {
    # Same password as PORTAINER_ADMIN_PASSWORD_HASH in .env (the plaintext).
    portainer-admin-password.file = ../../secrets/portainer-admin-password.age;
    # The client secret; its digest is in ./authelia.nix.
    portainer-oidc-secret.file = ../../secrets/portainer-oidc-secret.age;
  };

  systemd.services.portainer-oauth = {
    description = "Apply Portainer's Authelia OAuth login settings and its environments";
    after = [ "docker.service" "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${applyPortainerOauth}/bin/portainer-oauth";
    };
    unitConfig.OnFailure = [ "ntfy-infra-failure@portainer-oauth.service" ];
  };
  systemd.timers.portainer-oauth = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      RandomizedDelaySec = "1h";
      Persistent = true;
    };
  };
}
