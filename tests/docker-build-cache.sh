#!/usr/bin/env bash
# Checks that Docker keeps the build cache under the limit nix/module.nix sets,
# oldest first, and leaves images, containers, volumes and cache in use alone.
# It starts a rootless Docker of its own, in a temporary folder it removes:
# first with the module's settings, to fill the cache, then with a limit of
# 200 MB. The user's own Docker is never touched. Needs Linux, nix and the
# network, and takes about two minutes: Docker cleans up at most about
# once a minute.
#
#   tests/docker-build-cache.sh
set -euo pipefail
cd "$(dirname "$0")/.."

limit=200000000 # bytes; each build below adds 40 MB

tmp=$(mktemp -d /tmp/fleet-dbc.XXXXXX)
daemon=
held=
trap cleanup EXIT
cleanup() {
  [ -z "$held" ] || kill "$held" 2>/dev/null || true
  if [ -n "$daemon" ]; then
    docker rm -f running stopped >/dev/null 2>&1 || true
    kill "$daemon" 2>/dev/null || true
    wait "$daemon" 2>/dev/null || true
  fi
  # Its files belong to the user's subordinate ids.
  unshare --map-auto --map-root-user rm -rf "$tmp/data" "$tmp/exec" 2>/dev/null || true
  rm -rf "$tmp"
}

fail=0
check() { # <what> <command...>
  local what=$1
  shift
  if "$@" >/dev/null; then echo "ok: $what"; else echo "FAIL: $what" >&2; fail=1; fi
}

nix eval --json .#nixosConfigurations.ci.config --apply 'c: {
  settings = c.virtualisation.docker.rootless.daemon.settings;
  restart = c.systemd.user.services.docker.restartIfChanged;
  package = c.virtualisation.docker.rootless.package.outPath;
}' >"$tmp/config.json"
nix build --no-link .#nixosConfigurations.ci.config.virtualisation.docker.rootless.package
package=$(jq -r .package "$tmp/config.json")

check "both limits are the same" jq -e \
  '.settings.builder.gc | .defaultMaxUsedSpace != null and .defaultMaxUsedSpace == .defaultReservedSpace' \
  "$tmp/config.json"
check "a rebuild does not restart Docker" jq -e '.restart == false' "$tmp/config.json"

jq --arg limit "$limit" '.settings
  | .builder.gc.defaultMaxUsedSpace = $limit | .builder.gc.defaultReservedSpace = $limit' \
  "$tmp/config.json" >"$tmp/small.json"
jq .settings "$tmp/config.json" >"$tmp/module.json"

# Everything that would lead to the user's own Docker points into $tmp.
mkdir -p "$tmp/run" "$tmp/data" "$tmp/exec" "$tmp/client"
chmod 700 "$tmp/run"
export DOCKER_HOST="unix://$tmp/run/docker.sock" DOCKER_CONFIG="$tmp/client"
unset DOCKER_CONTEXT BUILDX_BUILDER
# The setuid newuidmap has to come first, as in the module's own service.
export PATH="/run/wrappers/bin:$package/bin:$PATH"
start() { # <settings>
  XDG_RUNTIME_DIR="$tmp/run" "$package/bin/dockerd-rootless" --config-file="$tmp/$1" \
    --data-root="$tmp/data" --exec-root="$tmp/exec" --pidfile="$tmp/run/docker.pid" \
    --exec-opt native.cgroupdriver=cgroupfs >"$tmp/log" 2>&1 &
  daemon=$!
  for _ in $(seq 60); do
    docker info >/dev/null 2>&1 && break
    kill -0 "$daemon" 2>/dev/null || break
    sleep 0.5
  done
  [ "$(docker info --format '{{.DockerRootDir}}' 2>/dev/null)" = "$tmp/data" ] ||
    { tail -20 "$tmp/log" >&2; echo "the test's Docker did not start" >&2; exit 1; }
}

start module.json
want=$(jq -r '.settings.builder.gc.defaultMaxUsedSpace | rtrimstr("GB")' "$tmp/config.json")GiB
docker buildx inspect >"$tmp/policy"
check "Docker reads the module's limit as $want" grep -q "Max Used Space: *$want\$" "$tmp/policy"

docker pull -q busybox >/dev/null || {
  # Docker Hub is down or limits this machine: take Google's copy of it.
  docker pull -q mirror.gcr.io/library/busybox >/dev/null &&
    docker tag mirror.gcr.io/library/busybox busybox
} || { echo "could not pull busybox from Docker Hub or mirror.gcr.io" >&2; exit 1; }
docker volume create kept-volume >/dev/null
docker run -d --restart always --name running -v kept-volume:/v busybox \
  sh -c 'echo data >/v/file; mkdir -p /www; exec httpd -f -h /www' >/dev/null
docker create --name stopped busybox true >/dev/null

build() { # <name> <docker build options...>: 40 MB that no other build shares
  docker build -q "${@:2}" - >/dev/null <<DOCKER
FROM busybox
RUN echo $1; dd if=/dev/urandom of=/blob bs=1000000 count=40 2>/dev/null
RUN echo $1; [ $1 != held ] || until wget -q -O /dev/null http://$server/go; do sleep 1; done
DOCKER
}
has() { # returns 0 if <name>'s cache is there, 1 if not, 2 if Docker can't say
  local cache
  # No pipe to grep -q: it stops reading early, and Docker then fails.
  cache=$(docker buildx du --verbose) || { echo "could not list the build cache" >&2; return 2; }
  [[ $cache == *"echo $1; dd"* ]]
}
gone() {
  local found=0
  has "$1" || found=$?
  [ "$found" = 1 ]
}
size() { # bytes of cache; what an image also uses doesn't count to the limit
  docker buildx du --verbose | awk '/^Private:/ { sub(/B$/, "", $2); print toupper($2) }' | numfmt --from=si
}

shrinks() { # waits until the cache is at most the limit and <name>'s is gone
  local after
  for _ in $(seq 60); do
    after=$(size)
    if [ "$after" -le "$limit" ] && gone "$1"; then break; fi
    sleep 2
  done
  echo "cache shrank to $after bytes"
  check "the cache shrinks to the limit" [ "$after" -le "$limit" ]
  check "it keeps about as much as the limit allows" [ "$after" -ge $((limit / 2)) ]
  check "the oldest cache is gone" gone "$1"
}

server=
build kept-image -t kept-image
for i in 1 2 3 4 5 6 7; do build "cache$i" --output type=cacheonly; done
before=$(size)
docker images -q | sort >"$tmp/images"
docker ps -aq | sort >"$tmp/containers"
echo "cache filled to $before bytes, small limit $limit"
check "the cache starts above the small limit" [ "$before" -gt "$limit" ]
check "the first build is in the cache" has cache1

# As when a context's Docker restarts after the limit was lowered.
kill "$daemon"
wait "$daemon" || true
start small.json
shrinks cache1
check "the newest cache stays" has cache7

# The oldest of the new cache, but its build still runs when Docker cleans up.
server=$(docker inspect -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' running)
build held --output type=cacheonly &
held=$!
until has held; do [ $? = 1 ]; kill -0 "$held"; sleep 0.5; done
for i in 8 9 10 11 12; do build "cache$i" --output type=cacheonly; done
shrinks cache8
check "the newest cache stays" has cache12
check "the running build's cache stays" has held
check "the running build still runs" kill -0 "$held"
docker exec running touch /www/go
wait "$held" && ok=0 || ok=1
held=
check "the running build finishes" [ "$ok" = 0 ]
check "images stay" sh -c 'docker images -q | sort | comm -23 "$1" - | grep -q . && exit 1 || exit 0' _ "$tmp/images"
check "an image built here still runs" docker run --rm kept-image test -s /blob
check "containers stay" sh -c 'docker ps -aq | sort | cmp -s "$1" -' _ "$tmp/containers"
check "the container that restarts by itself runs" [ "$(docker inspect -f '{{.State.Running}}' running)" = true ]
check "the volume keeps its data" [ "$(docker run --rm -v kept-volume:/v busybox cat /v/file)" = data ]

exit "$fail"
