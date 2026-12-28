# gcx, Grafana's CLI for people and agents, from the static Linux binary
# attached to each release (https://github.com/grafana/gcx/releases). nixpkgs'
# own is many releases behind.
{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  versionCheckHook,
}:

let
  source = lib.importJSON ./source.json;
  inherit (source) version;
in
stdenvNoCC.mkDerivation {
  pname = "gcx";
  inherit version;

  src = fetchurl {
    url = "https://github.com/grafana/gcx/releases/download/v${version}/gcx_${version}_linux_amd64.tar.gz";
    inherit (source) hash;
  };

  sourceRoot = ".";
  nativeBuildInputs = [ makeWrapper ];
  dontStrip = true;

  # gcx reports its usage to Grafana Labs unless told not to, and tells
  # agents nothing about it.
  installPhase = ''
    runHook preInstall
    install -Dm755 gcx $out/libexec/gcx
    makeWrapper $out/libexec/gcx $out/bin/gcx --set-default GCX_TELEMETRY disabled
    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  meta = {
    description = "CLI for Grafana: metrics, logs, traces, alerts and dashboards";
    homepage = "https://github.com/grafana/gcx";
    changelog = "https://github.com/grafana/gcx/releases/tag/v${version}";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "gcx";
    platforms = [ "x86_64-linux" ];
  };
}
