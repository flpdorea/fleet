# agent-browser, from the Linux binary attached to each release
# (https://github.com/vercel-labs/agent-browser/releases), driving nixpkgs'
# Chromium. Its skills come from the same tag's source.
{
  lib,
  stdenv,
  fetchurl,
  fetchFromGitHub,
  patchelf,
  makeWrapper,
  versionCheckHook,
  chromium,
}:

let
  source = lib.importJSON ./source.json;
  inherit (source) version;
  skills = fetchFromGitHub {
    owner = "vercel-labs";
    repo = "agent-browser";
    tag = "v${version}";
    hash = source.skillsHash;
  };
in
stdenv.mkDerivation {
  pname = "agent-browser";
  inherit version;

  src = fetchurl {
    url = "https://github.com/vercel-labs/agent-browser/releases/download/v${version}/agent-browser-linux-x64";
    inherit (source) hash;
  };

  dontUnpack = true;
  nativeBuildInputs = [ patchelf makeWrapper ];
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 $src $out/libexec/agent-browser
    patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} $out/libexec/agent-browser
    mkdir -p $out/share/agent-browser
    cp -r ${skills}/skills ${skills}/skill-data $out/share/agent-browser/
    makeWrapper $out/libexec/agent-browser $out/bin/agent-browser \
      --set AGENT_BROWSER_EXECUTABLE_PATH ${lib.getExe chromium} \
      --set-default AGENT_BROWSER_SKILLS_DIR $out/share/agent-browser/skill-data
    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];
  postInstallCheck = ''
    core=$($out/bin/agent-browser skills get core)
    grep -q '^name: core' <<<"$core"
  '';

  meta = {
    description = "Headless browser automation CLI for AI agents";
    homepage = "https://github.com/vercel-labs/agent-browser";
    changelog = "https://github.com/vercel-labs/agent-browser/releases/tag/v${version}";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "agent-browser";
    platforms = [ "x86_64-linux" ];
  };
}
