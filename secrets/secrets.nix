# agenix recipient rules. agenix reads this file from the current directory,
# so run it from secrets/:
#   nix run github:ryantm/agenix -- -i ~/.ssh/id_ed25519 -e <name>.age
let
  strip = s: builtins.replaceStrings [ "\n" ] [ "" ] s;

  operator = strip (builtins.readFile ../keys/operator.pub);

  # main's SSH host pubkey, read from the workstation (impure).
  mainHost = strip (builtins.readFile /etc/nixos/main-host-key.pub);

  mainSecrets = [ operator mainHost ];
in {
  "restic.env.age".publicKeys = mainSecrets;
  "acme-credentials.env.age".publicKeys = mainSecrets;
  "main-root-sshkey.age".publicKeys = mainSecrets;
  "tailscale-authkey.age".publicKeys = mainSecrets;
  "operator-password.age".publicKeys = mainSecrets;
  "grafana-secret-key.age".publicKeys = mainSecrets;
  "grafana-admin-password.age".publicKeys = mainSecrets;
  "grafana-oidc-secret.age".publicKeys = mainSecrets;
  "energy-db-password.age".publicKeys = mainSecrets;
  "authelia-jwt-secret.age".publicKeys = mainSecrets;
  "authelia-session-secret.age".publicKeys = mainSecrets;
  "authelia-storage-key.age".publicKeys = mainSecrets;
  "authelia-oidc-hmac-secret.age".publicKeys = mainSecrets;
  "authelia-oidc-issuer-key.age".publicKeys = mainSecrets;
  "portainer-admin-password.age".publicKeys = mainSecrets;
  "portainer-oidc-secret.age".publicKeys = mainSecrets;
}
