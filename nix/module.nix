{ self, anthropic-skills, mattpocock-skills }:
{ config, lib, pkgs, ... }:

let
  cfg = config.fleet;
  # Orca, Claude Code, agent-browser, gcx and the orca-otel-exporter plugin,
  # packaged in pkgs/.
  agentsFor = pkgs: import ../pkgs { inherit pkgs; };
  agents = agentsFor pkgs;
  allContexts = import ../homes/contexts.nix;
  contexts = lib.getAttrs cfg.contexts allContexts;
  forContexts = f: lib.mkMerge (lib.mapAttrsToList f contexts);

  # `fleet crew`: the crews of Orca bots on this machine.
  crewCli = pkgs.writeShellApplication {
    name = "fleet-crew";
    runtimeInputs = (with pkgs; [ coreutils diffutils findutils gnugrep gnused gum jq git ]) ++ [ agents.orca ];
    text = builtins.readFile ./crew.sh;
  };

  # Day-to-day command: login | pair | status | plugins for context users, the service
  # commands for both, rebuild for root, and a help message when run without
  # arguments.
  fleetCli = pkgs.writeShellApplication {
    name = "fleet";
    runtimeInputs = (with pkgs; [ coreutils gnugrep gnused jq git gh nix curl systemd tailscale util-linux ])
      ++ [ crewCli config.system.build.nixos-rebuild config.services.grafana.package ];
    runtimeEnv = {
      FLEET_GRAFANA_PORT = toString cfg.monitoring.grafanaPort;
      # The plugin's files; `fleet plugins approve` installs them into Orca.
      FLEET_ORCA_OTEL = "${agents.orca-otel-exporter}";
    };
    text = builtins.readFile ./fleet.sh;
  };

  # Starts an agent for each new /agent comment of yours on an issue
  # (fleet-agent-comments-<ctx>).
  agentComments = pkgs.writeShellApplication {
    name = "fleet-agent-comments";
    runtimeInputs = (with pkgs; [ coreutils gnugrep gnused jq gh ]) ++ [ agents.orca ];
    text = builtins.readFile ./agent-comments.sh;
  };

  # Claude Code hook that keeps signing and merging to the right bots of a
  # crew (homes/claude-settings.json runs it by name).
  crewGuard = pkgs.writeShellApplication {
    name = "fleet-crew-guard";
    runtimeInputs = with pkgs; [ coreutils gnugrep gnused jq git ];
    text = builtins.readFile ./crew-guard.sh;
  };

  # Removes the folders old agent sessions left in /tmp
  # (fleet-session-cleanup-<ctx>).
  sessionCleanup = pkgs.writeShellApplication {
    name = "fleet-session-cleanup";
    runtimeInputs = with pkgs; [ coreutils findutils gawk gnugrep gnused ];
    text = builtins.readFile ./session-cleanup.sh;
  };

  setupScript = pkgs.writeShellApplication {
    name = "fleet-setup-user";
    runtimeInputs = (with pkgs; [ coreutils gnused gnugrep jq procps git gh bash nodejs_22 mise ]) ++ [ agents.orca agents.claude-code ];
    text = builtins.readFile ./setup-user.sh;
  };

  # Matt Pocock's skills fleet installs, as paths in his repository. The
  # first group are slash commands only a person can start; the second,
  # skills the agent loads itself, which the first group needs too
  # (docs/workflow.md).
  pocockSkills = [
    "productivity/grill-me"
    "productivity/wait-what"
    "engineering/grill-with-docs"
    "engineering/to-spec"
    "engineering/to-tickets"
    "engineering/improve-codebase-architecture"
    "engineering/retro"

    "productivity/grilling"
    "productivity/writing-for-agents"
    "engineering/domain-modeling"
    "engineering/codebase-design"
    "engineering/tdd"
    "engineering/diagnosing-bugs"
  ];

  # Fails the evaluation, which CI runs, instead of a rebuild on the machine
  # when an update of the input moves or renames one of them.
  pocockSkill = path:
    lib.throwIfNot (builtins.pathExists "${mattpocock-skills}/skills/${path}/SKILL.md")
      "mattpocock-skills has no skills/${path}: it moved or was renamed; update pocockSkills in nix/module.nix"
      "${mattpocock-skills}/skills/${path}";

  # Skills installed globally for Claude Code contexts: ours (homes/skills),
  # Anthropic's skill-creator and the ones of Matt Pocock's above, pinned by
  # their inputs.
  claudeSkills = pkgs.runCommand "fleet-claude-skills" { } ''
    mkdir -p $out
    cp -r ${../homes/skills}/. $out/
    cp -r ${anthropic-skills}/skills/skill-creator $out/
    cp -r ${lib.concatMapStringsSep " " pocockSkill pocockSkills} $out/
  '';

  # The vitest queue (nix/vitest-queue/), loaded into every Node process of a
  # context with vitestSlots. Node does not start when a file it must load is
  # missing, and open sessions keep their NODE_OPTIONS for as long as they
  # live. So it is copied out of the store, to a path that no rebuild,
  # rollback or garbage collection removes. Never delete or move it there,
  # also when the queue itself goes.
  vitestQueueDir = "/var/lib/fleet/vitest-queue";
  vitestQueue = "${vitestQueueDir}/preload.js";

  # The units `fleet start|stop|restart|run` acts on, which a context user may
  # manage for its own context only (the polkit rule below). Each runs as
  # that user, so this grants nothing it could not do to its own processes.
  ctxUnits = ctx: [
    "orca-serve-${ctx}.service"
    "fleet-setup-${ctx}.service"
    "fleet-keyring-${ctx}.service"
    "fleet-agent-comments-${ctx}.service"
    "fleet-agent-comments-${ctx}.timer"
  ];

  # Every process of a context runs in the user's own slice, user-<uid>.slice:
  # its SSH sessions, its systemd manager (rootless Docker), the terminals
  # Orca opens, and the system units below, which would otherwise sit in
  # system.slice outside any per-user limit.
  ctxSlice = c: "user-${toString c.uid}.slice";

  # The user's session bus, which its systemd manager runs (users are
  # lingering, so it is up from boot without a login).
  userBus = c: "unix:path=/run/user/${toString c.uid}/bus";

  # Waits, for 60 s at most, until the default keyring answers unlocked on
  # the bus that DBUS_SESSION_BUS_ADDRESS names. It runs after the daemon
  # starts in fleet-keyring-<ctx>, so that unit is only active once the
  # keyring is usable, and before orca-serve-<ctx>, which checks for a
  # keyring once when it starts: Orca must not start without it.
  keyringReady = pkgs.writeShellScript "fleet-keyring-ready" ''
    end=$((SECONDS + 60))
    while [ "$SECONDS" -lt "$end" ]; do
      ${pkgs.glib.bin}/bin/gdbus call --session --timeout 1 \
        --dest org.freedesktop.secrets \
        --object-path /org/freedesktop/secrets/aliases/default \
        --method org.freedesktop.DBus.Properties.Get \
        org.freedesktop.Secret.Collection Locked 2>/dev/null \
        | ${pkgs.gnugrep}/bin/grep -q false && exit 0
      ${pkgs.coreutils}/bin/sleep 0.5
    done
    echo "fleet-keyring: the default keyring is still locked or missing after 60 s; see fleet logs keyring" >&2
    exit 1
  '';

  # How much disk the Docker build cache of each context may keep.
  dockerBuildCache = "20GB";

  miseConfig = lib.importTOML ../homes/mise.toml;

  # mise shims come first so project and default runtimes win over nodejs_22.
  userPath = ctx: "/home/${ctx}/.local/share/mise/shims:/home/${ctx}/.local/bin:/home/${ctx}/.npm-global/bin:/run/wrappers/bin:/run/current-system/sw/bin";
in
{
  imports = [
    (import ./monitoring.nix { inherit agentsFor; })
    (lib.mkRemovedOptionModule [ "fleet" "ntfyBaseUrl" ] "fleet no longer runs ntfy: the Orca app notifies the phone.")
  ];

  options.fleet = {
    enable = lib.mkEnableOption "fleet (headless Orca + its orchestration skills)";

    contexts = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (builtins.attrNames allContexts));
      default = builtins.attrNames allContexts;
      description = "Contexts to create on this machine.";
    };

    authorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "SSH public keys accepted for the context users.";
    };

    tailscaleAuthKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "File holding a Tailscale auth key (kept outside the Nix store).";
    };

    disabledServices = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf (lib.types.enum [ "agent-comments" "pr-ready" ]));
      default = { };
      example = { work = [ "agent-comments" ]; };
      description = ''
        Polled services to turn off, per context. Their timer is not
        installed, so they never run on their own; `fleet run` still runs
        them once.
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      assertions = [
        {
          assertion = lib.all (ctx: lib.elem ctx cfg.contexts) (builtins.attrNames cfg.disabledServices);
          message = "fleet.disabledServices names a context missing from fleet.contexts.";
        }
        # Without it, mise compiles Ruby in every context that lacks one, and
        # the build fails here.
        {
          assertion = miseConfig.tools ? ruby -> (miseConfig.settings.ruby.compile or null) == false;
          message = "homes/mise.toml must set ruby.compile = false: all_compile = false does not make mise use the prebuilt Ruby.";
        }
        # Docker refuses to start with a size it can't read, which would only
        # show at its next restart.
        {
          assertion = builtins.match "[1-9][0-9]*GB" dockerBuildCache != null;
          message = "dockerBuildCache in nix/module.nix must be a whole number of GB, such as \"20GB\".";
        }
      ];
      # "pr-ready" is still accepted so that machines which turned it off keep
      # evaluating after the service was removed.
      warnings = lib.optional (lib.any (lib.elem "pr-ready") (builtins.attrValues cfg.disabledServices))
        "fleet.disabledServices: pr-ready no longer exists; remove it from /etc/nixos/fleet.nix.";

      nix.settings = {
        experimental-features = [ "nix-command" "flakes" ];
      };
      nix.gc = {
        automatic = true;
        dates = "weekly";
        options = "--delete-older-than 14d";
      };
      nixpkgs.config.allowUnfree = true;

      # Only SSH is open to the internet; Orca is reachable through the tailnet only.
      services.openssh = {
        enable = true;
        settings.PasswordAuthentication = false;
        settings.KbdInteractiveAuthentication = false;
      };
      services.tailscale = {
        enable = true;
        authKeyFile = cfg.tailscaleAuthKeyFile;
        extraUpFlags = [ "--hostname=fleet" ];
      };
      networking.firewall = {
        enable = true;
        allowedTCPPorts = [ 22 ];
        trustedInterfaces = [ "tailscale0" ];
      };

      # Agents install tools that have no Nix package (npm and release binaries);
      # nix-ld lets those generic Linux binaries run on NixOS.
      programs.nix-ld.enable = true;

      # Containers for agents: rootless Docker, one daemon per context user
      # (a systemd user service). Joining the docker group of a rootful daemon
      # would amount to root and let one context read the other's files.
      # Published ports are ordinary user sockets, so the firewall still applies.
      virtualisation.docker.rootless = {
        enable = true;
        setSocketVariable = true;
        # Docker removes build cache by itself, after a build or a start, but
        # by default only above 80% of the disk or with less than 20% of it
        # free. The maximum is the limit. The reserved space also sets when
        # cache mounts unused for 2 days go: once the whole cache is above
        # 13.8% of it, or above 512 MB without it.
        daemon.settings.builder.gc = {
          defaultReservedSpace = dockerBuildCache;
          defaultMaxUsedSpace = dockerBuildCache;
        };
      };
      # Restarting the daemon stops the context's running containers, so a
      # rebuild that changes it (these settings, a new Docker) leaves the old
      # one running until the user restarts it: docs/operations.md.
      systemd.user.services.docker.restartIfChanged = false;

      # Cloud images (Contabo's Ubuntu among them) leave an EFI partition on
      # the disk even though the machine boots GRUB from BIOS. systemd's
      # gpt-auto generator then tries to mount it on /boot, fails, and leaves
      # /boot dead: dbus-broker cannot set up its sandbox and GRUB cannot
      # write its menu, so nixos-rebuild can neither activate nor install.
      boot.kernelParams = [ "systemd.gpt_auto=0" ];

      environment.systemPackages =
        (with pkgs; [ git gh tmux jq curl nodejs_22 mise gcc gnumake pkg-config ])
        # agent-browser: headless browser for agents (visual-validation skill),
        # wrapped with its own Nix Chromium. gcx: Grafana from the command line,
        # pointed at this machine's Grafana by monitoring.nix.
        ++ [ agents.orca agents.claude-code agents.agent-browser agents.gcx fleetCli crewGuard sessionCleanup ];

      # Per-user PATH (mise shims first) and global npm prefix, no sudo needed.
      environment.extraInit = ''
        export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"
        export NPM_CONFIG_PREFIX="$HOME/.npm-global"
      ''
      # Each context's own variables (env in homes/contexts.nix). Orca reads
      # a login shell's environment for the agents and terminals it starts,
      # so new ones follow a rebuild without restarting it.
      + lib.concatStrings (lib.concatLists (lib.mapAttrsToList (ctx: c:
        lib.mapAttrsToList (name: value: ''
          if [ "$USER" = ${lib.escapeShellArg ctx} ]; then export ${name}=${lib.escapeShellArg value}; fi
        '') (c.env or { })) contexts))
      # The vitest queue, for the contexts with vitestSlots. Only when its file
      # is there, or no Node process would start. Two words, not --require=:
      # Node 8 refuses that. Not in the Orca server's own environment: Electron
      # has no use for it and warns about it.
      + lib.concatStrings (lib.mapAttrsToList (ctx: _: ''
        if [ "$USER" = ${lib.escapeShellArg ctx} ] && [ -r ${vitestQueue} ]; then
          case " ''${NODE_OPTIONS-} " in
            *${vitestQueue}*) ;;
            *) export NODE_OPTIONS="''${NODE_OPTIONS:+$NODE_OPTIONS }--require ${vitestQueue}" ;;
          esac
        fi
      '') (lib.filterAttrs (_: c: c ? vitestSlots) contexts));

      # Installed whether or not a context uses it, so that a fix also reaches
      # sessions from when one did. Each file is replaced in one step: a Node
      # process may start at any moment. preload.js goes last, as it loads the other.
      # An unchanged file is left alone, or every `node --watch` that loaded it
      # restarts. After a failure the old files stay, and the lone `false` is
      # what makes the activation count it: its ERR trap skips all but the last
      # command of an && list.
      system.activationScripts.fleetVitestQueue = ''
        install -d -m 755 /var/lib/fleet ${vitestQueueDir}
        for f in vitest-queue.js preload.js; do
          new=${./vitest-queue}/$f old=${vitestQueueDir}/$f tmp=${vitestQueueDir}/.$f.new
          [ -s $old ] && [ "$(sha256sum < $new)" = "$(sha256sum < $old)" ] && continue
          install -m 644 $new $tmp && mv -fT $tmp $old && continue
          rm -f $tmp
          false
          break
        done
      '';

      # Language runtimes: mise, configured system-wide (homes/mise.toml) and
      # installed per user by fleet-setup-<ctx>. gcc and make are for native
      # extensions and for linking Rust.
      environment.etc."mise/config.toml".source = ../homes/mise.toml;

      environment.etc."fleet/contexts.json".text = builtins.toJSON contexts;

      # Lets each context user start, stop and restart its own context's
      # units (ctxUnits) without sudo, through `fleet`. Nothing else.
      security.polkit.enable = true;
      security.polkit.extraConfig = lib.concatMapStrings (ctx: ''
        polkit.addRule(function (action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              subject.user == ${builtins.toJSON ctx} &&
              ${builtins.toJSON (ctxUnits ctx)}.indexOf(action.lookup("unit")) >= 0 &&
              ["start", "stop", "restart"].indexOf(action.lookup("verb")) >= 0) {
            return polkit.Result.YES;
          }
        });
      '') (builtins.attrNames contexts);

      # Keeps the services' logs in /var/log/fleet from filling the disk.
      # Not Orca's: it prints its pairing link only when it starts, and
      # `fleet pair` reads it there. copytruncate keeps each file's owner, so
      # its context user can still read it.
      services.logrotate.settings.fleet = {
        files = map (svc: "/var/log/fleet/${svc}-*.log") [ "setup" "agent-comments" "keyring" "session-cleanup" ];
        frequency = "weekly";
        rotate = 4;
        compress = true;
        copytruncate = true;
        missingok = true;
        notifempty = true;
      };

      # Creates each context's keyring key on first boot: a random secret in
      # /var/lib/fleet/keyring/<ctx>, readable by root only. fleet-keyring-<ctx>
      # unlocks the keyring with it.
      systemd.services.fleet-keyring-keys = {
        description = "fleet: create the contexts' keyring keys";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          UMask = "0077";
        };
        script = ''
          mkdir -p /var/lib/fleet/keyring
          for ctx in ${lib.escapeShellArgs (builtins.attrNames contexts)}; do
            key=/var/lib/fleet/keyring/$ctx
            [ -s "$key" ] && continue
            head -c 32 /dev/urandom | base64 > "$key.tmp"
            # On disk before the rename: a crash must not leave an empty key,
            # which the next boot would replace, locking the keyring for good.
            sync "$key.tmp"
            mv "$key.tmp" "$key"
            sync /var/lib/fleet/keyring
          done
        '';
      };

      systemd.tmpfiles.rules = [
        "d /var/log/fleet 0711 root root -"
        # Shared by every context's Xvfb; sticky so no user can remove another's socket.
        "d /tmp/.X11-unix 1777 root root -"
      ];
    }

    # The attribute names at this level must not depend on cfg: the module
    # system reads them to find which options are defined, before cfg exists.
    # So the per-context loop goes inside each option's value.
    {
      users.users = forContexts (ctx: c: {
        ${ctx} = {
          isNormalUser = true;
          uid = c.uid;
          openssh.authorizedKeys.keys = cfg.authorizedKeys;
          # Starts the user's systemd manager at boot, and with it the
          # rootless Docker daemon, without anyone logging in.
          linger = true;
        };
      });

      # Each service of a context logs to /var/log/fleet/<service>-<ctx>.log,
      # owned by the context user so that `fleet logs` can read it: the
      # system journal is for root only.
      systemd.tmpfiles.rules =
        lib.concatLists (lib.mapAttrsToList (ctx: _:
          map (svc: "f /var/log/fleet/${svc}-${ctx}.log 0600 ${ctx} users -")
            [ "orca" "setup" "agent-comments" "keyring" "session-cleanup" ]) contexts);

      systemd.services = forContexts (ctx: c: {
        # Prepares the user: installs Orca's orca-cli and orchestration skills
        # globally for Claude Code. Runs at boot and on every rebuild
        # that changes the repo or Orca, so the skills follow Orca updates.
        "fleet-setup-${ctx}" = {
          description = "fleet: prepare ${ctx}";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" "fleet-keyring-${ctx}.service" ];
          after = [ "network-online.target" "fleet-keyring-${ctx}.service" ];
          restartTriggers = [ agents.orca self.outPath claudeSkills ];
          environment = {
            # gh finds its token in the keyring as well as in hosts.yml.
            DBUS_SESSION_BUS_ADDRESS = userBus c;
            FLEET_CONTEXT = ctx;
            FLEET_CLAUDE_SETTINGS = "${../homes/claude-settings.json}";
            FLEET_CLAUDE_MD = "${../homes/CLAUDE.md}";
            FLEET_CLAUDE_SKILLS = "${claudeSkills}";
            FLEET_BOTS = "${../homes/bots}";
            NPM_CONFIG_PREFIX = "/home/${ctx}/.npm-global";
          };
          path = [ setupScript ];
          script = ''
            export PATH="${userPath ctx}:$PATH"
            exec fleet-setup-user
          '';
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = ctx;
            Slice = ctxSlice c;
            StandardOutput = "append:/var/log/fleet/setup-${ctx}.log";
            StandardError = "append:/var/log/fleet/setup-${ctx}.log";
          };
        };

        # The context's Secret Service, which Orca needs to save its account
        # sign-in (`orca auth login`). A desktop login would start
        # gnome-keyring and unlock it with the user's password; with no
        # login, this runs it on the user's session bus and unlocks the
        # login keyring with the key from fleet-keyring-keys, which it reads
        # on stdin. The first start creates the keyring with that key.
        #
        # What this protects: the secrets at rest. login.keyring in the home
        # is encrypted with a key outside it, so a copy or backup of
        # /home/<ctx> alone does not reveal them. What it does not: once
        # unlocked, gnome-keyring hands any secret to any process of the
        # user that asks on the bus, agents included, and root can read
        # everything. It gives no isolation from processes running as the
        # user.
        "fleet-keyring-${ctx}" = {
          description = "fleet: ${ctx}'s keyring";
          wantedBy = [ "multi-user.target" ];
          requires = [ "fleet-keyring-keys.service" ];
          wants = [ "user@${toString c.uid}.service" ];
          after = [ "fleet-keyring-keys.service" "user@${toString c.uid}.service" ];
          # A keyring that cannot be unlocked (the key and login.keyring out
          # of step) fails every time: give up after 5 tries in 10 minutes
          # instead of filling the log. docs/operations.md has the fix.
          startLimitIntervalSec = 600;
          startLimitBurst = 5;
          environment = {
            DBUS_SESSION_BUS_ADDRESS = userBus c;
            XDG_RUNTIME_DIR = "/run/user/${toString c.uid}";
          };
          serviceConfig = {
            User = ctx;
            Slice = ctxSlice c;
            ExecStart = "${pkgs.gnome-keyring}/bin/gnome-keyring-daemon --foreground --unlock --components=secrets";
            ExecStartPost = keyringReady;
            # Above keyringReady's 60 s, so its message reaches the log.
            TimeoutStartSec = 90;
            # Lets the daemon lock its memory, as the NixOS gnome-keyring
            # wrapper does, so the unlocked secrets never reach swap.
            AmbientCapabilities = "CAP_IPC_LOCK";
            # Opened by systemd as root: the user never reads the key file.
            StandardInput = "file:/var/lib/fleet/keyring/${ctx}";
            StandardOutput = "append:/var/log/fleet/keyring-${ctx}.log";
            StandardError = "append:/var/log/fleet/keyring-${ctx}.log";
            Restart = "always";
            RestartSec = 10;
          };
        };

        # The context's headless Orca server. It waits for the Tailscale IP so
        # the pairing address it advertises is reachable from the tailnet only.
        "orca-serve-${ctx}" = {
          description = "Orca server (${ctx})";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" "fleet-setup-${ctx}.service" "fleet-keyring-${ctx}.service" ];
          after = [ "network-online.target" "tailscaled.service" "fleet-setup-${ctx}.service" "fleet-keyring-${ctx}.service" ];
          # Restarting the server kills the workers in flight. After a rebuild
          # that updates Orca, restart it at a quiet moment:
          #   fleet restart orca
          restartIfChanged = false;
          environment = {
            NPM_CONFIG_PREFIX = "/home/${ctx}/.npm-global";
            LIBGL_ALWAYS_SOFTWARE = "1";
            # The user's session bus, where fleet-keyring-<ctx> serves the
            # keyring. Finding it there unlocked, Orca starts its browser
            # engine with --password-store=gnome-libsecret and seals its
            # sign-in with it; it falls back to its unencrypted store when it
            # is missing or locked. orca serve rejects Chromium switches, so
            # the switch cannot be named on its command line instead.
            DBUS_SESSION_BUS_ADDRESS = userBus c;
          }
          # Also here, for when Orca cannot read the login shell's.
          // (c.env or { });
          path = [ agents.orca pkgs.tailscale pkgs.coreutils pkgs.xvfb ];
          script = ''
            ip=""
            for _ in $(seq 60); do
              ip=$(tailscale ip -4 2>/dev/null | head -1) && [ -n "$ip" ] && break
              sleep 5
            done
            if [ -z "$ip" ]; then
              echo "no Tailscale IP; as root, run: tailscale up" >&2
              exit 1
            fi
            # orca-ide serve needs an X display and, without one, starts its own
            # Xvfb on the fixed display :99. Every context would then share
            # :99: a restart in one takes the other's display down, and stale
            # files left by a crash belong to one user, so the sticky /tmp
            # stops the other from taking :99 over. Each context gets its own
            # display instead (port 6768 -> :68), which Orca accepts as is.
            # Nothing else uses that number, so leftovers here are ours.
            d=${toString (c.orcaPort - 6700)}
            rm -f "/tmp/.X$d-lock" "/tmp/.X11-unix/X$d"
            Xvfb ":$d" -screen 0 1280x1024x24 -nolisten tcp &
            for _ in $(seq 50); do [ -S "/tmp/.X11-unix/X$d" ] && break; sleep 0.1; done
            [ -S "/tmp/.X11-unix/X$d" ] || { echo "Xvfb did not start on :$d" >&2; exit 1; }
            export DISPLAY=":$d"

            # Agents inherit this PATH: the harness, git, gh and the user's own tools.
            export PATH="${userPath ctx}:$PATH"
            # The user's rootless Docker daemon. Login shells get this from
            # setSocketVariable; this service has no XDG_RUNTIME_DIR.
            export DOCKER_HOST="unix:///run/user/$(id -u)/docker.sock"
            cd "$HOME"
            # The absolute path: the PATH above puts ~/.local/bin first, where
            # an old orca-ide link can be left over and would pin the server
            # to the Orca it points to, whatever version the rebuild installed.
            exec ${agents.orca}/bin/orca-ide serve --port ${toString c.orcaPort} --pairing-address "$ip"
          '';
          serviceConfig = {
            User = ctx;
            Slice = ctxSlice c;
            # Orca checks for the keyring once, when it starts. Started
            # without it, Orca would fall back to its unencrypted store and
            # lose a sign-in the keyring sealed, so it waits for the keyring
            # and fails without it; Restart= then tries again. Not Requires=:
            # a keyring restart on rebuild must not kill the running agents.
            ExecStartPre = keyringReady;
            Restart = "on-failure";
            RestartSec = 10;
            StandardOutput = "append:/var/log/fleet/orca-${ctx}.log";
            StandardError = "append:/var/log/fleet/orca-${ctx}.log";
          };
        };

        # Polls GitHub for new /agent comments of the user on issues of the
        # repos in the context's Orca, and starts an agent in a new worktree
        # for each (nix/agent-comments.sh). Polling keeps everything on the
        # VPS: no inbound path from GitHub, no new port.
        "fleet-agent-comments-${ctx}" = {
          description = "fleet: start ${ctx}'s agents from /agent comments";
          wants = [ "network-online.target" ];
          after = [ "network-online.target" "orca-serve-${ctx}.service" "fleet-keyring-${ctx}.service" ];
          environment = {
            # gh finds its token in the keyring as well as in hosts.yml.
            DBUS_SESSION_BUS_ADDRESS = userBus c;
            FLEET_CONTEXT = ctx;
          };
          serviceConfig = {
            Type = "oneshot";
            User = ctx;
            Slice = ctxSlice c;
            ExecStart = lib.getExe agentComments;
            StandardOutput = "append:/var/log/fleet/agent-comments-${ctx}.log";
            StandardError = "append:/var/log/fleet/agent-comments-${ctx}.log";
          };
        };

        # Removes the user's session folders in /tmp/claude-<uid> that were
        # unused for 3 days and are not open (nix/session-cleanup.sh). A
        # tmpfiles age rule would take old files out of folders still in use.
        # No sandboxing here: the script must see the user's processes and
        # the real /tmp.
        "fleet-session-cleanup-${ctx}" = {
          description = "fleet: remove ${ctx}'s old agent session folders";
          serviceConfig = {
            Type = "oneshot";
            User = ctx;
            Slice = ctxSlice c;
            Nice = 19;
            IOSchedulingClass = "idle";
            ExecStart = lib.getExe sessionCleanup;
            StandardOutput = "append:/var/log/fleet/session-cleanup-${ctx}.log";
            StandardError = "append:/var/log/fleet/session-cleanup-${ctx}.log";
          };
        };
      });

      # The same share of the machine for every context. The limits are
      # relative, so they follow the hardware after a VPS upgrade: equal CPU
      # and IO weights split the machine evenly while every context is busy
      # and let one use it all while the others are idle; memory is a
      # percentage of physical RAM, so one context cannot run the machine out
      # of memory for the others. MemoryHigh throttles and reclaims first;
      # MemoryMax is where the kernel OOM-kills inside that context only.
      # logind creates user-<uid>.slice as a transient unit, so these are
      # drop-ins on it.
      systemd.slices = forContexts (ctx: c: {
        "user-${toString c.uid}" = {
          overrideStrategy = "asDropin";
          sliceConfig = {
            CPUWeight = 100;
            IOWeight = 100;
            MemoryHigh = "42%";
            MemoryMax = "45%";
          };
        };
      });

      # A polled service turned off in fleet.disabledServices gets no timer.
      systemd.timers = forContexts (ctx: _:
        let on = svc: !lib.elem svc (cfg.disabledServices.${ctx} or [ ]); in
        lib.optionalAttrs (on "agent-comments") {
          "fleet-agent-comments-${ctx}" = {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnBootSec = "2min";
              OnUnitActiveSec = "1min";
            };
          };
        } // {
          "fleet-session-cleanup-${ctx}" = {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = "*-*-* 04:30:00";
              Persistent = true;
            };
          };
        });
    }
  ]);
}
