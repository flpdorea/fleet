# Claude Code, from the native binary Anthropic publishes for each version
# (the same build its installer downloads). Wrapper settings follow
# numtide/llm-agents.nix (MIT).
{
  lib,
  stdenv,
  fetchurl,
  patchelf,
  makeWrapper,
  versionCheckHook,
  bubblewrap,
  socat,
}:

let
  source = lib.importJSON ./source.json;
  inherit (source) version;
in
stdenv.mkDerivation {
  pname = "claude-code";
  inherit version;

  src = fetchurl {
    url = "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/${version}/linux-x64/claude";
    inherit (source) hash;
  };

  dontUnpack = true;
  nativeBuildInputs = [ patchelf makeWrapper ];

  # A Bun single-file executable: its JavaScript is appended to the ELF.
  # Setting the interpreter keeps it; stripping or shrinking the RUNPATH
  # would not, so the fixup leaves the binary alone otherwise.
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 $src $out/bin/claude
    patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} $out/bin/claude
    runHook postInstall
  '';

  # No auto-update or installation checks: the version is the one pinned
  # here. CLAUDE_CODE_CERT_STORE=system trusts the machine's CA bundle rather
  # than the roots compiled in, so cacert updates apply. bubblewrap and socat
  # are what Claude Code's sandbox runs commands with.
  postFixup = ''
    wrapProgram $out/bin/claude \
      --argv0 claude \
      --set DISABLE_AUTOUPDATER 1 \
      --set DISABLE_INSTALLATION_CHECKS 1 \
      --set-default FORCE_AUTOUPDATE_PLUGINS 1 \
      --set-default CLAUDE_CODE_CERT_STORE system \
      --set-default DISABLE_NON_ESSENTIAL_MODEL_CALLS 1 \
      --prefix PATH : ${lib.makeBinPath [ bubblewrap socat ]}
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];
  preInstallCheck = "export HOME=$(mktemp -d)";

  meta = {
    description = "Agentic coding tool that lives in your terminal";
    homepage = "https://claude.com/claude-code";
    changelog = "https://github.com/anthropics/claude-code/releases";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "claude";
    platforms = [ "x86_64-linux" ];
  };
}
