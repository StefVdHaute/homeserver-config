# Authelia: the accounts and the single sign-on for the services, at
# auth.DOMAIN (Caddy and the guest node `guest` proxy to it).
#
# Who may open what (groups in the user file):
#   admins        everything below
#   seafile       Seafile
#   vaultwarden   Vaultwarden
#
# OIDC apps: Grafana, Portainer, WUD, Vaultwarden, Seafile (oidcClients).
# Apps without OIDC get the login from Caddy (`import authelia` in the
# Caddyfile): Lidarr, slskd, AdGuard Home (forwardAuthApps).
#
# Users live in ${usersFile}, which is state, not config: Authelia writes a
# new password hash into it. `authelia-add-user` adds a user with a random
# password; the user then sets one with "Reset password?" on the login page.
# Authelia sends no email: it writes the message with the link to
# ${notificationFile} (root only), and the operator passes the link on.
#
# Port 9091 on the host; the firewall opens it on the proxy bridge and on the
# trusted tailscale0.

{ config, lib, pkgs, siteConfig, ... }:

let
  domain = siteConfig.acmeDomain;
  port = 9091;
  stateDir = "/var/lib/authelia-main";
  usersFile = "${stateDir}/users.yml";
  notificationFile = "${stateDir}/notification.txt";
  secret = name: config.age.secrets."authelia-${name}".path;

  forwardAuthApps = [ "lidarr" "slskd" "adguard" ];

  # client_secret is the PBKDF2 digest of the secret that the app holds:
  #   authelia crypto hash generate pbkdf2 --variant sha512
  oidcClients = [
    {
      client_id = "grafana";
      client_name = "Grafana";
      client_secret = "$pbkdf2-sha512$310000$PLbUgPpsJAh6AyXtT12f3A$.5BLxpi7Xug1lADvJEYWKfU3iB1ozFsdcOOoF75PibkfnVSuk2dcs8gDhoiN1vDk2ZSApuComvkYm5v/4JEIsA";
      redirect_uris = [ "https://grafana.${domain}/login/generic_oauth" ];
      authorization_policy = "admins";
      token_endpoint_auth_method = "client_secret_basic";
    }
    {
      client_id = "portainer";
      client_name = "Portainer";
      client_secret = "$pbkdf2-sha512$310000$MgeWp.CgKnIhxLDj4szWGw$vMI4Cq/apRDzdIEGG0xeBHdVUz2bdgh/I0zC7gPuS1zsRsoSjQN.RlZ4rh2l6b95Mc8XcDfK9OE9yXOmehAEOA";
      redirect_uris = [ "https://portainer.${domain}" ];
      authorization_policy = "admins";
      token_endpoint_auth_method = "client_secret_post";
    }
    {
      client_id = "wud";
      client_name = "WUD";
      client_secret = "$pbkdf2-sha512$310000$Yu3vLmi/JkA/G9YU69M2lg$T6VERFC6vdSqpS2Z/qM/ka4A8SN5KqDPRRsPxIZn8M/mGjVE1TmVKSe3X70rQgl4nPNCa76zYKzdNDJB6HNDPw";
      redirect_uris = [ "https://wud.${domain}/auth/oidc/authelia/cb" ];
      authorization_policy = "admins";
      token_endpoint_auth_method = "client_secret_basic";
    }
    {
      client_id = "vaultwarden";
      client_name = "Vaultwarden";
      client_secret = "$pbkdf2-sha512$310000$t3kXPZQ4g/HZz1cPtdob3w$4xrA9GB2dI0RVA0Fo89KbnrAr8p5bPKUq8fKPn9m.7fKtQ9J0X2sbQPTqbSVNojiJtxF9EeUIcOsMOncqcPxMA";
      redirect_uris = [ "https://vaultwarden.${domain}/identity/connect/oidc-signin" ];
      authorization_policy = "vaultwarden";
      token_endpoint_auth_method = "client_secret_basic";
    }
    {
      client_id = "seafile";
      client_name = "Seafile";
      client_secret = "$pbkdf2-sha512$310000$4R3.NFFCI2qnRRKK7q0EbA$V0r/MF5bMmfA3amA9W9bBo0aaVxa5t0MoReBRXWo9HsM3k4/i.TgDXDUDLOdPPMUsbHD2PXKFhHSNHmDg1mjfg";
      redirect_uris = [ "https://seafile.${domain}/oauth/callback/" ];
      authorization_policy = "seafile";
      token_endpoint_auth_method = "client_secret_basic";
    }
  ];

  # `admins` may log in to every app.
  groupPolicy = group: {
    default_policy = "deny";
    rules = map (g: { policy = "one_factor"; subject = "group:${g}"; })
      (lib.unique [ "admins" group ]);
  };

  addUser = pkgs.writeShellApplication {
    name = "authelia-add-user";
    runtimeInputs = [ config.services.authelia.instances.main.package pkgs.yq-go ];
    text = ''
      if [ $# -lt 3 ]; then
        echo "usage: authelia-add-user <username> <email> <display name> [group...]" >&2
        exit 1
      fi
      export NAME=$1 EMAIL=$2 DISPLAY_NAME=$3
      shift 3
      GROUPS_CSV=$(IFS=,; echo "$*")
      export GROUPS_CSV

      if [ "$(yq '.users | has(strenv(NAME))' ${usersFile})" = true ]; then
        echo "user $NAME exists already" >&2
        exit 1
      fi
      # Nobody knows this password: the user sets one through "Reset password?".
      DIGEST=$(authelia crypto hash generate argon2 --random --random.length 64 | sed -n 's/^Digest: //p')
      export DIGEST
      yq -i '.users[strenv(NAME)] = {
        "displayname": strenv(DISPLAY_NAME),
        "email": strenv(EMAIL),
        "password": strenv(DIGEST),
        "groups": (strenv(GROUPS_CSV) | split(",") | map(select(. != "")))
      }' ${usersFile}
      chown authelia-main:authelia-main ${usersFile}
      chmod 0600 ${usersFile}
      echo "added $NAME; the user now selects \"Reset password?\" at https://auth.${domain}"
      echo "then send the link from: sudo cat ${notificationFile}"
    '';
  };
in
{
  age.secrets = lib.genAttrs
    (map (n: "authelia-${n}") [ "jwt-secret" "session-secret" "storage-key" "oidc-hmac-secret" "oidc-issuer-key" ])
    (name: { file = ../../secrets + "/${name}.age"; owner = "authelia-main"; });

  services.authelia.instances.main = {
    enable = true;
    secrets = {
      jwtSecretFile = secret "jwt-secret";
      sessionSecretFile = secret "session-secret";
      storageEncryptionKeyFile = secret "storage-key";
      oidcHmacSecretFile = secret "oidc-hmac-secret";
      oidcIssuerPrivateKeyFile = secret "oidc-issuer-key";
    };
    settings = {
      theme = "auto";
      # 0.0.0.0 so Caddy (Docker) can reach it.
      server.address = "tcp://0.0.0.0:${toString port}/";
      authentication_backend.file = {
        path = usersFile;
        watch = true;
      };
      session.cookies = [ {
        inherit domain;
        authelia_url = "https://auth.${domain}";
      } ];
      storage.local.path = "${stateDir}/db.sqlite3";
      notifier.filesystem.filename = notificationFile;

      access_control = {
        default_policy = "deny";
        rules = [ {
          domain = map (app: "${app}.${domain}") forwardAuthApps;
          subject = "group:admins";
          policy = "one_factor";
        } ];
      };

      identity_providers.oidc = {
        authorization_policies = lib.genAttrs [ "admins" "seafile" "vaultwarden" ] groupPolicy;
        # Most of these apps read the claims from the ID token.
        claims_policies.id_token.id_token =
          [ "email" "email_verified" "name" "preferred_username" "groups" ];
        clients = map (client: client // {
          scopes = [ "openid" "email" "profile" "groups" ];
          claims_policy = "id_token";
        }) oidcClients;
      };
    };
  };

  systemd.services.authelia-main = {
    preStart = ''
      [ -e ${usersFile} ] || echo 'users: {}' > ${usersFile}
    '';
    unitConfig.OnFailure = [ "ntfy-infra-failure@authelia-main.service" ];
  };

  environment.systemPackages = [ addUser ];

  networking.firewall.interfaces.br-proxy.allowedTCPPorts = [ port ];
}
