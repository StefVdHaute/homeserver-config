{ config, lib, pkgs, dotfiles, ... }:

let
  # The zsh plugins in Arch's /usr/share/zsh/plugins/<name>/ layout, for the
  # Stow-managed .zshrc via ZSH_PLUGIN_DIR. Symlinks: the plugins source
  # sibling files by relative path.
  zshPluginDir = pkgs.runCommand "zsh-plugins-archlayout" { } ''
    mkdir -p $out/fzf-tab $out/zsh-autosuggestions $out/zsh-syntax-highlighting
    ln -s ${pkgs.zsh-fzf-tab}/share/fzf-tab/* $out/fzf-tab/
    ln -s ${pkgs.zsh-autosuggestions}/share/zsh/plugins/zsh-autosuggestions/* $out/zsh-autosuggestions/
    ln -s ${pkgs.zsh-syntax-highlighting}/share/zsh-syntax-highlighting/* $out/zsh-syntax-highlighting/
  '';

  # The "default" cursor theme libwayland-cursor uses when XCURSOR_THEME is
  # unset; it inherits Adwaita.
  defaultCursorTheme = pkgs.runCommand "default-cursor-theme" { } ''
    mkdir -p $out/share/icons/default
    printf '[Icon Theme]\nName=default\nComment=Redirect to Adwaita\nInherits=Adwaita\n' \
      > $out/share/icons/default/index.theme
  '';

  # The LD_PRELOAD adblock shim.
  spotifyAdblock = pkgs.callPackage ../../modules/spotify-adblock/package.nix { };

  blenderMcp = pkgs.callPackage ../../modules/blender-mcp/package.nix { };

  # Wi-Fi power save off on AC, on on battery: power save on the MT7922 adds
  # jitter in games.
  wifiPowerSaveByAc = pkgs.writeShellScript "wifi-powersave-by-ac" ''
    if [ "$(cat /sys/class/power_supply/ACAD/online)" = 1 ]; then ps=off; else ps=on; fi
    for dev in /sys/class/net/*/wireless; do
      ${pkgs.iw}/bin/iw dev "$(basename "$(dirname "$dev")")" set power_save "$ps"
    done
  '';

  # The plugin only reads .tap helpers from its own compiled-in LIBEXECDIR, so
  # xarchiver.tap is installed into the rebuilt plugin's $out.
  thunarArchivePluginWithXarchiver = pkgs.thunar-archive-plugin.overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      install -Dm555 ${pkgs.xarchiver}/libexec/thunar-archive-plugin/xarchiver.tap \
        $out/libexec/thunar-archive-plugin/xarchiver.tap
    '';
  });

  # xfce4-mime-helper alone, without xfce4-settings' .desktop files: exo
  # execs it for Thunar's "Open Terminal Here".
  xfce4MimeHelper = pkgs.runCommand "xfce4-mime-helper" { } ''
    mkdir -p $out/bin
    ln -s ${pkgs.xfce4-settings}/bin/xfce4-mime-helper $out/bin/xfce4-mime-helper
  '';

  # Runs Discord natively on Wayland; NIXOS_OZONE_WL is unset on this host.
  discordWayland = pkgs.discord.override {
    commandLineArgs =
      "--ozone-platform=wayland --enable-features=WaylandWindowDecorations --enable-wayland-ime=true";
  };

  # Install this, never plain pkgs.spotify: the .desktop Exec is PATH-relative.
  # Runs natively on Wayland, so Hyprland's fractional scale applies; the
  # flags match the dotfiles' spotify-flags.conf, which only Arch's launcher reads.
  spotifyAdblocked = pkgs.symlinkJoin {
    name = "spotify-adblocked";
    paths = [ pkgs.spotify ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/spotify \
        --set LD_PRELOAD ${spotifyAdblock}/lib/libspotifyadblock.so \
        --add-flags "--enable-features=UseOzonePlatform --ozone-platform=wayland"
    '';
  };

  gnomeKeyringUnlock = pkgs.writers.writePython3 "gnome-keyring-unlock" { }
    (builtins.readFile ./gnome-keyring-unlock.py);
in
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/common.nix
  ];

  # Limine lists this install and the Arch UKI on the other NVMe in one menu.
  #
  # secureBoot signs with the sbctl keys Arch already enrolled (/var/lib/sbctl).
  # autoGenerateKeys must stay false: new keys replace the enrolled db and
  # Arch stops booting. The same goes for `sbctl create-keys`, `setup` and
  # `enroll-keys`, and for clearing Secure Boot in the firmware. A reinstall
  # copies /var/lib/sbctl to /mnt/var/lib/sbctl before nixos-install; the
  # Limine installer exits without it.
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.timeout = 3;
  boot.loader.limine = {
    enable = true;
    maxGenerations = 10;
    secureBoot = {
      enable = true;
      autoGenerateKeys = false;
    };
    extraEntries = ''
      /Arch Linux
          protocol: efi
          path: uuid(b57468df-5404-499b-b84e-5b8ea0108ce6):/EFI/Linux/arch-linux.efi

      /Arch Linux (fallback initramfs)
          protocol: efi
          path: uuid(b57468df-5404-499b-b84e-5b8ea0108ce6):/EFI/Linux/arch-linux-fallback.efi
    '';
  };

  # Hibernate target is the btrfs swapfile declared in disko.nix.
  boot.resumeDevice =
    "/dev/mapper/${config.disko.devices.disk.nixos.content.partitions.luks.content.name}";

  # Recreating the swapfile changes this; re-read it with
  # `btrfs inspect-internal map-swapfile -r /swap/swapfile`.
  boot.kernelParams = [ "resume_offset=533760" ];

  # Power off after the image write, without the ACPI S4 platform hooks.
  systemd.sleep.settings.Sleep.HibernateMode = "shutdown";

  boot.kernelPackages = pkgs.linuxPackages_latest;

  # The nixpkgs default kernel as a fallback boot entry.
  specialisation.lts.configuration = {
    boot.kernelPackages = lib.mkForce pkgs.linuxPackages;
  };

  # NumLock on at the LUKS prompt.
  boot.initrd.systemd.storePaths = [ "${pkgs.kbd}/bin/setleds" ];

  boot.initrd.systemd.services.numlock = {
    description = "Enable NumLock on the console";
    wantedBy = [ "initrd.target" ];
    after = [ "systemd-vconsole-setup.service" ];
    before = [ "cryptsetup-pre.target" "systemd-ask-password-console.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig.Type = "oneshot";
    script = "${pkgs.kbd}/bin/setleds -D +num < /dev/console";
  };

  # `.#workstation` evaluates only if /etc/nixos/site.nix exists as a real
  # file; do not materialize it via `environment.etc`.

  networking.hostName = "workstation";

  # No incoming SSH, also not over Tailscale: common.nix enables it for the servers.
  services.openssh.enable = lib.mkForce false;

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  # Password is set imperatively before first reboot; without it first boot
  # locks out. nixos-enter keeps the host's PATH, so passwd needs its full path:
  #   nixos-enter --root /mnt -c '/nix/var/nix/profiles/system/sw/bin/passwd stef'
  users.mutableUsers = true;

  users.users.stef = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" "audio" "input" "docker" "gamemode" ];
    shell = pkgs.zsh;
  };

  # The dotfiles' home/ modules (fonts, git, ssh, tmux, user session
  # variables); the rest of ~ stays Stow-managed. Activation fails on a file
  # it does not own: `stow -D` a moved package before the switch.
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    users.stef = {
      imports = [ dotfiles.homeModules.default ];
      home.stateVersion = "26.05";
    };
  };

  # Makes the root-owned @games subvolume writable by stef.
  systemd.tmpfiles.rules = [ "d /home/stef/Games 0755 stef users -" ];

  # Populates /bin and /usr/bin from PATH via a FUSE overlay, so non-Nix
  # shebangs resolve.
  services.envfs.enable = true;

  # uwsm runs Hyprland as a systemd user session; the desktop's user units
  # need the environment it exports.
  programs.hyprland = {
    enable = true;
    withUWSM = true;
  };
  programs.hyprlock.enable = true;   # also registers the hyprlock PAM service
  programs.zsh.enable = true;

  # direnv + nix-direnv (cached devShells, GC-rooted); hooks into /etc/zshrc.
  programs.direnv.enable = true;

  programs.thunar = {
    enable = true;
    plugins = [ thunarArchivePluginWithXarchiver pkgs.thunar-volman ];
  };

  programs.firefox = {
    enable = true;
    policies.SearchEngines.Default = "DuckDuckGo";

    # uBlock Origin in every profile (also the one the Firefox DevTools MCP
    # server starts), with its default lists plus the cookie notice lists.
    # filterLists replaces the selection in the dashboard at each start.
    policies.ExtensionSettings."uBlock0@raymondhill.net" = {
      installation_mode = "normal_installed";
      install_url = "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi";
    };
    policies."3rdparty".Extensions."uBlock0@raymondhill.net".toOverwrite.filterLists = [
      "user-filters"
      "ublock-filters"
      "ublock-badware"
      "ublock-privacy"
      "ublock-quick-fixes"
      "ublock-unbreak"
      "easylist"
      "easyprivacy"
      "urlhaus-1"
      "plowe-0"
      "fanboy-cookiemonster"
      "ublock-cookies-easylist"
    ];
  };

  # Opens TCP+UDP 1714-1764 for discovery on the LAN.
  programs.kdeconnect.enable = true;

  # Battery state for kdeconnect's battery plugin (and anything else that
  # asks Solid/UPower about the laptop battery).
  services.upower.enable = true;

  services.gvfs.enable = true;
  services.tumbler.enable = true;

  # extraCompatPackages adds GE-Proton to Steam's compatibility dropdown.
  programs.steam = {
    enable = true;
    extraCompatPackages = [ pkgs.proton-ge-bin ];

    # Translates X11 input events to libei for Steam Input under Wayland.
    extest.enable = true;

    protontricks.enable = true;

    # Gamescope-wrapped Big Picture session at SDDM.
    gamescopeSession.enable = true;
  };

  programs.gamescope.enable = true;

  # Games opt in with the Steam launch option `gamemoderun %command%`.
  programs.gamemode.enable = true;

  # Opens text files in nvim; xdg-terminal-exec in systemPackages supplies
  # the terminal nvim.desktop (Terminal=true) needs.
  xdg.mime.defaultApplications =
    let
      nvim = "nvim.desktop";
      firefox = "firefox.desktop";
      thunar = "thunar.desktop";
      mpv = "mpv.desktop";
      gimp = "gimp.desktop";
    in
    {
      "text/plain" = nvim;
      "text/markdown" = nvim;
      "text/english" = nvim;
      "text/x-makefile" = nvim;
      "text/x-c" = nvim;
      "text/x-chdr" = nvim;
      "text/x-csrc" = nvim;
      "text/x-c++" = nvim;
      "text/x-c++hdr" = nvim;
      "text/x-c++src" = nvim;
      "text/x-moc" = nvim;
      "text/x-java" = nvim;
      "text/x-pascal" = nvim;
      "text/x-tcl" = nvim;
      "text/x-tex" = nvim;
      "application/x-shellscript" = nvim;

      "application/pdf" = firefox;
      "image/jpeg" = firefox;
      "image/png" = firefox;
      "image/apng" = firefox;
      "image/gif" = firefox;
      "image/webp" = firefox;
      "image/avif" = firefox;
      "image/svg+xml" = firefox;
      "image/bmp" = firefox;
      "image/vnd.microsoft.icon" = firefox;

      "inode/directory" = thunar;
      "inode/mount-point" = thunar;

      # xdg-open does not resolve MIME aliases. The apps below claim only the
      # old alias of these current names.
      "video/matroska" = mpv;
      "audio/matroska" = mpv;
      "audio/x-ms-asx" = mpv;
      "application/smil+xml" = mpv;
      "text/x-shellscript" = nvim;
      "text/tcl" = nvim;
      "application/vnd.gerber" = "org.kicad.gerbview.desktop";
      "image/vnd.adobe.photoshop" = gimp;
      "image/vnd.zbrush.pcx" = gimp;
      "image/wmf" = gimp;
      "application/fits" = gimp;
    };

  # hyprland-uwsm is the session generated by programs.uwsm.
  services.displayManager = {
    sddm = {
      enable = true;
      wayland.enable = true;
    };
    defaultSession = "hyprland-uwsm";
  };

  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;

    # Initial volume for sources with no stored route volume. Cubed amplitude:
    # 0.001 = 0.1³ is the 10% slider (ALC295 Capture 0dB, Mic Boost off).
    wireplumber.extraConfig."51-default-source-volume" = {
      "wireplumber.settings"."device.routes.default-source-volume" = 0.001;
    };
  };

  # The packages' own user units, started with the graphical session. The
  # Quickshell bar's unit is Stow-managed (~/.config/systemd/user) and enabled
  # once with `systemctl --user enable --now quickshell.service`.
  systemd.packages = with pkgs; [ mako hypridle hyprpaper ];
  systemd.user.services.mako.wantedBy = [ "graphical-session.target" ];
  systemd.user.services.hypridle.wantedBy = [ "graphical-session.target" ];
  systemd.user.services.hyprpaper = {
    wantedBy = [ "graphical-session.target" ];
    # hyprpaper exits with status 0 when the compositor crashes.
    serviceConfig = {
      Restart = "always";
      RestartSec = 2;
    };
  };

  # Drop-in for every XDG autostart app (polkit agent, applets, KDE Connect):
  # start-hyprland restarts a crashed Hyprland, and these must come back with it.
  systemd.user.units."app-@autostart.service" = {
    overrideStrategy = "asDropin";
    text = ''
      [Service]
      Restart=on-failure
      RestartSec=2
    '';
  };

  hardware.bluetooth.enable = true;
  services.blueman.enable = true;

  # The bar's mail widget: GOA holds the Google sign-in and keeps its tokens in
  # gnome-keyring, which the login PAM stack (included by sddm) unlocks.
  # pass-cli keeps its key there too.
  services.gnome.gnome-online-accounts.enable = true;
  services.gnome.gnome-keyring.enable = true;

  # A fingerprint login gives PAM no password, so the login keyring stays
  # locked. This unit unlocks it before the compositor starts, with the keyring
  # password sealed to this TPM and user. The daemon unlocks only
  # ~/.local/share/keyrings/login.keyring. Seal the password (again after each
  # keyring password change) with:
  #   systemd-ask-password -n | systemd-creds --user encrypt \
  #     --name=keyring-password - ~/.config/credstore.encrypted/keyring-password
  systemd.user.services.gnome-keyring-unlock = {
    description = "Unlock the login keyring with the TPM-sealed password";
    wantedBy = [ "graphical-session-pre.target" ];
    before = [ "graphical-session-pre.target" ];
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "10s";
      LoadCredentialEncrypted = "keyring-password";
      # The PAM-started daemon accepts an unlock only after this initialization;
      # XDG autostart otherwise does it after the compositor is up.
      ExecStartPre = "${pkgs.gnome-keyring}/bin/gnome-keyring-daemon --start --components=secrets";
      ExecStart = "${gnomeKeyringUnlock} %d/keyring-password";
    };
  };

  # PAM starts gnome-keyring-daemon inside the login session, so it ends at
  # logout. This stops the user manager, and goa-daemon under it, at the same
  # moment, so goa-daemon always talks to the current session's keyring daemon.
  services.logind.settings.Login.UserStopDelaySec = 0;

  # Read by the Stow-managed ~/.config/zsh/.zshrc.
  environment.variables.ZSH_PLUGIN_DIR = "${zshPluginDir}";

  # theme-mode finds the Breeze colour schemes under /run/current-system/sw.
  environment.pathsToLink = [ "/share/color-schemes" ];

  services.fwupd.enable = true;
  services.fprintd.enable = true;

  # SDDM and TTY logins: the password first, then the fingerprint reader. An
  # empty password goes straight to the reader.
  security.pam.services.login.rules.auth.fprintd.order =
    config.security.pam.services.login.rules.auth.unix.order + 50;

  # hyprlock reads the fingerprint itself (auth.fingerprint in hyprlock.conf);
  # pam_fprintd would claim the same reader.
  security.pam.services.hyprlock.fprintAuth = false;

  services.ratbagd.enable = true;   # piper is its GUI

  # Makes the battery charge-limit node writable by wheel, for the dotfiles'
  # battery-charge-limit script. The EC persists the value across reboots.
  # The ACAD rule sets Wi-Fi power save from the AC state.
  services.udev.extraRules = ''
    SUBSYSTEM=="power_supply", KERNEL=="BAT1", ATTR{charge_control_end_threshold}!="", RUN+="${pkgs.coreutils}/bin/chgrp wheel /sys/class/power_supply/BAT1/charge_control_end_threshold", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys/class/power_supply/BAT1/charge_control_end_threshold"
    SUBSYSTEM=="power_supply", KERNEL=="ACAD", RUN+="${wifiPowerSaveByAc}"
  '';

  # NetworkManager sets power save again on each connect, so the dispatcher
  # applies the AC state after it.
  networking.networkmanager.dispatcherScripts = [{
    type = "basic";
    source = pkgs.writeShellScript "wifi-powersave-dispatch" ''
      if [ "$2" = up ]; then exec ${wifiPowerSaveByAc}; fi
    '';
  }];

  services.printing = {
    enable = true;
    cups-pdf.enable = true;
  };
  services.avahi = {
    enable = true;
    nssmdns4 = true;                # .local name resolution via nsswitch
    openFirewall = true;
  };

  virtualisation.docker = {
    enable = true;
    autoPrune.enable = true;
  };

  # The weekly prune takes only images without a container and the build cache.
  # The module's `docker system prune` also deletes stopped containers.
  systemd.services.docker-prune.serviceConfig.ExecStart =
    let docker = lib.getExe config.virtualisation.docker.package;
    in lib.mkForce [
      "${docker} image prune --all --force"
      "${docker} builder prune --all --force"
    ];

  # Authenticate once with `tailscale up`.
  services.tailscale = {
    useRoutingFeatures = "client";
    # Delegates control to stef so `tailscale up`/`status` need no sudo.
    extraSetFlags = [ "--operator=stef" ];
  };

  nixpkgs.config.allowUnfreePredicate = pkg:
    builtins.elem (lib.getName pkg) [
      "claude-code"
      "discord"
      "discord-unwrapped"
      "spotify"
      "steam"
      "steam-unwrapped"
      "steam-run"
    ];

  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [ "/" ];
  };

  # Baseline CLI tools come from modules/common.nix
  environment.systemPackages = with pkgs; [
    # Wayland desktop
    alacritty
    quickshell         # the top bar; config and user unit are Stow-managed
    libnotify          # notify-send, for the bar's and the bin/ scripts' toasts
    gnome-online-accounts-gtk  # adds the Google account the bar's mail reads
    wofi
    mako
    hyprpaper
    hypridle
    brightnessctl
    pavucontrol
    grim
    slurp
    wl-clipboard
    cliphist
    playerctl
    wdisplays
    wev
    networkmanagerapplet
    polkit_gnome        # polkit agent, started from XDG autostart by uwsm
    xfce4MimeHelper     # Thunar's "Open Terminal Here"
    xdg-terminal-exec   # the terminal GLib uses for Terminal=true
    qt6.qtwayland
    adwaita-icon-theme       # real XCURSOR theme…
    defaultCursorTheme       # …plus the "default" name Wayland clients ask for
    gnome-themes-extra       # Adwaita-dark for GTK3 and Qt; gtk+3 ships neither
    kdePackages.breeze       # Breeze{Dark,Light}.colors, which theme-mode merges into kdeglobals

    # Shell + CLI
    python3           # interpreter for Claude Code plugin hooks (hookify)
    neovim            # plugins come from the Stow-managed ~/.config/nvim
    stow
    file
    unzip
    jq
    ripgrep
    fd
    bat
    fzf
    fastfetch
    tmux
    zsh-autosuggestions      # sourced by the Stow-managed .zshrc
    zsh-syntax-highlighting
    zsh-completions
    zsh-fzf-tab

    # Development
    cmake
    vscodium           # VS Code OSS build, without the Microsoft telemetry
    # Newest Anthropic release; bump: modules/claude-code/update.sh
    (claude-code.override { manifest = lib.importJSON ../../modules/claude-code/manifest.zst.json; })
    glab               # forge-status (the bar's code review): `glab auth login`
    gh                 # forge-status: `gh auth login`

    # System tools
    sbctl              # inspect/verify the Secure Boot chain: sbctl status|verify
    proton-pass-cli    # pass-cli, for agenda's url_command feeds
    gitleaks           # secret scan in the dotfiles' Claude Code hooks
    nix-update         # bumps modules/spotify-adblock: nix-update --flake spotify-adblock --version=stable
    piper
    pipewire.jack      # pw-jack: runs a JACK client on PipeWire
    nvtop
    pciutils           # lspci: friendly GPU names in the bar's GPU tooltip
    gparted
    qdirstat
    xarchiver

    # Phone
    android-tools      # adb + fastboot
    scrcpy             # phone screen mirror + control over adb
    sshfs              # kdeconnect's "browse files" mounts the phone with it

    # Apps
    spotifyAdblocked   # pkgs.spotify + the LD_PRELOAD adblock shim
    discordWayland     # pkgs.discord + the Wayland flags its wrapper gates off
    gimp
    blender
    blenderMcp
    kicad
    (openscad-unstable.overrideAttrs { doCheck = false; })  # dev snapshot; the 2021.01 release lacks the Manifold backend
    orca-slicer
    freecad
    mpv
    qbittorrent
    gnome-calculator
    prismlauncher      # Minecraft; wrapper bundles the JDKs each MC version needs
  ];

  # Fallback allow/deny lists for spotifyAdblock; ~/.config/spotify-adblock/
  # config.toml overrides it. Without either, the shim aborts Spotify on startup.
  environment.etc."spotify-adblock/config.toml".source =
    "${spotifyAdblock}/share/spotify-adblock/config.toml";

  environment.etc."mpv/mpv.conf".text = "hwdec=auto-safe\n";   # mpv defaults to CPU decoding

  # The MCP add-on appears as a read-only System extension; enable it once in
  # Preferences, with "Allow Online Access" on.
  environment.sessionVariables.BLENDER_SYSTEM_EXTENSIONS =
    "${blenderMcp}/share/blender/extensions";

  programs.gnupg.agent = {
    enable = true;
    pinentryPackage = pkgs.pinentry-curses;
  };

  fonts.packages = with pkgs; [
    noto-fonts
    noto-fonts-color-emoji
    adwaita-fonts  # Adwaita Mono, ranked for monospace by the dotfiles' fonts.conf
    nerd-fonts.jetbrains-mono
    nerd-fonts.fira-code
  ];

  system.stateVersion = "26.05";
}
