# Orca, from the .deb that upstream attaches to each release
# (https://github.com/stablyai/orca/releases). fleet runs it headless
# (`orca-ide serve`), but the package is the whole Electron app, patched for
# NixOS. Adapted from numtide/llm-agents.nix (MIT).
{
  lib,
  stdenvNoCC,
  fetchurl,
  binutils,
  autoPatchelfHook,
  makeWrapper,
  gobject-introspection,
  wrapGAppsHook3,
  python3,
  versionCheckHook,

  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  atk,
  cairo,
  cups,
  dbus,
  expat,
  gcc-unwrapped,
  glib,
  gtk3,
  libX11,
  libxcb,
  libXcomposite,
  libXdamage,
  libXext,
  libXfixes,
  libXrandr,
  libxkbcommon,
  libgbm,
  nspr,
  nss,
  pango,
  # The libraries of systemd only, not its whole closure.
  systemdLibs,

  libglvnd,
  libsecret,
  libnotify,
  libpulseaudio,
  libayatana-appindicator,
  libXcursor,
  pipewire,
  wayland,

  # `orca serve` and the computer-use surface shell out to these; the .deb
  # declares them as Depends.
  git,
  coreutils,
  openssh,
  which,
  wl-clipboard,
  xclip,
  xdotool,
  xdg-utils,
  xvfb,
  xvfb-run,

  # For XDG_ICON_DIRS and GSETTINGS_SCHEMAS_PATH.
  adwaita-icon-theme,
  gsettings-desktop-schemas,
}:

let
  source = lib.importJSON ./source.json;
  inherit (source) version;
  computerUsePython = python3.withPackages (ps: [ ps.pygobject3 ]);
  runtimeTools = [
    coreutils
    git
    openssh
    python3
    which
    wl-clipboard
    xclip
    xdg-utils
    xdotool
    xvfb
    xvfb-run
    # Account switching in Orca's Antigravity integration.
    glib.bin
    libsecret
  ];
in
stdenvNoCC.mkDerivation {
  pname = "orca";
  inherit version;

  src = fetchurl {
    url = "https://github.com/stablyai/orca/releases/download/v${version}/orca-ide_${version}_amd64.deb";
    inherit (source) hash;
  };

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
    gobject-introspection
    wrapGAppsHook3
  ];

  buildInputs = [
    adwaita-icon-theme
    alsa-lib
    at-spi2-atk
    at-spi2-core
    atk
    cairo
    cups
    dbus
    expat
    gcc-unwrapped.lib
    glib
    gsettings-desktop-schemas
    gtk3
    libgbm
    libX11
    libxcb
    libXcomposite
    libXdamage
    libXext
    libXfixes
    libXrandr
    libxkbcommon
    nspr
    nss
    pango
    systemdLibs
  ];

  # dlopen()ed at runtime, so not found through DT_NEEDED: listing them puts
  # them on the RUNPATH. libglvnd goes on the wrapper's LD_LIBRARY_PATH
  # instead: ANGLE's bundled libEGL.so dlopen()s the native libEGL.so.1, and a
  # RUNPATH on that one object does not survive fixup, so without it Chromium
  # falls back to SwiftShader.
  runtimeDependencies = [
    # The Wayland clipboard helper dlopens GTK for its Xwayland fallback.
    gtk3
    libayatana-appindicator
    libnotify
    libpulseaudio
    libsecret
    libXcursor
    pipewire
    wayland
  ];

  unpackPhase = ''
    runHook preUnpack
    ${lib.getExe' binutils "ar"} x $src
    tar xf data.tar.*
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    # Keep upstream's opt/Orca layout, so the bundled libraries, resources/
    # and app.asar.unpacked resolve relative to the binary.
    mkdir -p $out/lib $out/bin $out/share
    cp -a opt/Orca $out/lib/Orca
    cp -a usr/share/icons $out/share/icons

    # chrome-sandbox needs setuid root, which a store path never has;
    # Electron falls back to user namespaces.
    rm -f $out/lib/Orca/chrome-sandbox
    rm -rf $out/lib/Orca/resources/node_modules/@koromix/koffi-linux-*/musl_*
    chmod +x $out/lib/Orca/orca-ide $out/lib/Orca/resources/bin/orca-ide

    mkdir -p $out/libexec
    cat > $out/libexec/orca-computer-use.py <<EOF
    import os
    import sys
    os.execv("$out/libexec/orca-computer-use-python", ["$out/libexec/orca-computer-use-python", *sys.argv[1:]])
    EOF

    runHook postInstall
  '';

  dontWrapGApps = true;
  # resources/orcad-template holds the daemon builds Orca uploads to remote
  # hosts and checks by sha256: they must stay unpatched and unstripped.
  dontStrip = true;
  dontAutoPatchelf = true;

  postFixup = ''
    autoPatchelf \
      $(find "$out/lib/Orca" -mindepth 1 -maxdepth 1 ! -name resources) \
      $(find "$out/lib/Orca/resources" -mindepth 1 -maxdepth 1 ! -name orcad-template ! -name runtime)

    # The CLI's Bun runtime (Orca 1.4.324 and later) is a single-file
    # executable whose JavaScript is appended to the ELF: rewriting its
    # RUNPATH corrupts it and every `orca` command segfaults. It needs only
    # glibc, so only its interpreter is set.
    for runtime in $(find "$out/lib/Orca/resources/runtime" -type f -name orca-runtime 2>/dev/null); do
      patchelf --set-interpreter "$(patchelf --print-interpreter "$out/lib/Orca/orca-ide")" "$runtime"
    done

    makeWrapper "${lib.getExe computerUsePython}" "$out/libexec/orca-computer-use-python" \
      "''${gappsWrapperArgs[@]}" \
      --add-flags "$out/lib/Orca/resources/computer-use-linux/runtime.py"

    launcherArgs=(
      "''${gappsWrapperArgs[@]}"
      --prefix XDG_DATA_DIRS : "$XDG_ICON_DIRS"
      --set-default ORCA_COMPUTER_DESKTOP_SCRIPT_PROVIDER_PATH "$out/libexec/orca-computer-use.py"
      --suffix PATH : "${lib.makeBinPath runtimeTools}"
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ libglvnd ]}"
    )
    # The packaged app takes no NODE_OPTIONS and prints a warning when it is
    # set, as fleet does for the vitest queue. Upstream's launcher below
    # already removes it.
    makeWrapper "$out/lib/Orca/orca-ide" "$out/bin/orca-ide" "''${launcherArgs[@]}" \
      --unset NODE_OPTIONS
    wrapProgram "$out/lib/Orca/resources/bin/orca-ide" "''${launcherArgs[@]}"
    ln -s "$out/lib/Orca/resources/bin/orca-ide" "$out/bin/orca"
  '';

  doInstallCheck = true;
  versionCheckProgram = "${placeholder "out"}/bin/orca";
  nativeInstallCheckInputs = [ versionCheckHook ];
  # Orca writes to its home directory when it starts. The marker makes the
  # CLI run through its Bun runtime, as it does once a server has started,
  # so the check covers that path too.
  preInstallCheck = ''
    export HOME=$(mktemp -d)
    mkdir -p "$HOME/.config/orca/runtime/bun-aot/${version}"
    touch "$HOME/.config/orca/runtime/bun-aot/${version}/.cli-enabled"
  '';

  meta = {
    description = "ADE for working with a fleet of parallel coding agents";
    homepage = "https://onorca.dev";
    changelog = "https://github.com/stablyai/orca/releases/tag/v${version}";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "orca-ide";
    platforms = [ "x86_64-linux" ];
  };
}
