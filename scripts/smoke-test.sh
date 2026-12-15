#!/usr/bin/env bash

set -Eeuo pipefail

image=${1:-dsh-docker:smoke}
expected_version=${DSH_EXPECTED_VERSION:-0.3.0-rc.2}
smoke_with_cua=${SMOKE_WITH_CUA:-1}
smoke_with_browser=${SMOKE_WITH_BROWSER:-0}
container="dsh-docker-smoke-${RANDOM}-$$"
volume="${container}-home"
workspace_dir=$(mktemp -d)
smoke_uid=${SMOKE_UID:-$(id -u)}
smoke_gid=${SMOKE_GID:-$(id -g)}
endpoint=''
token=''
loopback_cookie=''

if (( smoke_uid == 0 || smoke_gid == 0 )); then
  smoke_uid=1000
  smoke_gid=1000
fi

if [[ "$smoke_with_browser" == 1 && "$smoke_with_cua" != 1 ]]; then
  echo '[smoke] SMOKE_WITH_BROWSER=1 requires SMOKE_WITH_CUA=1' >&2
  exit 1
fi

log() {
  printf '[smoke] %s\n' "$*" >&2
}

cleanup() {
  docker rm --force "$container" >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  if [[ -n "$workspace_dir" && "$workspace_dir" == /tmp/* ]]; then
    rm -rf -- "$workspace_dir"
  fi
}

finish() {
  local status=$?
  trap - EXIT
  if (( status != 0 )); then
    log "failed with exit status $status"
    docker logs "$container" >&2 2>/dev/null || true
  fi
  cleanup
  exit "$status"
}
trap finish EXIT

first_set_cookie() {
  tr -d '\r' | grep -i '^set-cookie:' | head -n 1 | cut -d' ' -f2- | cut -d';' -f1
}

mint_cookie() {
  local authority=$1
  curl --silent --show-error --max-time 5 \
    -D - --output /dev/null \
    --header "Host: $authority" \
    "http://${endpoint}/?token=${token}" \
    | first_set_cookie
}

wait_for_web() {
  local web_html
  for _ in $(seq 1 120); do
    if [[ "$(docker inspect --format '{{.State.Running}}' "$container")" != true ]]; then
      docker logs "$container" >&2
      return 1
    fi
    endpoint=$(docker port "$container" 3080/tcp 2>/dev/null | tail -n 1 || true)
    if [[ -z "$endpoint" ]]; then
      sleep 1
      continue
    fi
    token=$(docker logs "$container" 2>/dev/null \
      | grep -oE '[?&]token=[A-Za-z0-9_-]+' | tail -n 1 | cut -d= -f2 || true)
    if [[ -z "$token" ]]; then
      sleep 1
      continue
    fi
    loopback_cookie=$(curl --silent --show-error --max-time 2 \
      -D - --output /dev/null \
      "http://${endpoint}/?token=${token}" | first_set_cookie || true)
    if [[ -z "$loopback_cookie" ]]; then
      sleep 1
      continue
    fi
    web_html=$(curl --fail --silent --max-time 2 \
      --header "Cookie: $loopback_cookie" \
      "http://${endpoint}/" 2>/dev/null || true)
    if grep -qi '<!doctype html' <<<"$web_html"; then
      sleep 3
      [[ "$(docker inspect --format '{{.State.Running}}' "$container")" == true ]]
      return 0
    fi
  done
  docker logs "$container" >&2
  return 1
}

fetch_file() {
  # $1 authority (empty for loopback), $2 origin, $3 cookie, $4 output, $5 path
  local authority=${1:-}
  local origin=${2:-}
  local cookie=${3:-}
  local output=$4
  local path=$5
  local -a headers=()
  if [[ -n "$authority" ]]; then
    headers+=(--header "Host: $authority")
  fi
  if [[ -n "$origin" ]]; then
    headers+=(--header "Origin: $origin")
  fi
  if [[ -n "$cookie" ]]; then
    headers+=(--header "Cookie: $cookie")
  fi
  # dsh 0.2.2 and later answer an authenticated read with 302 to a versioned URL
  # (?path=..&v=..) and serves the body only when it is followed, so follow
  # redirects the way a browser client does. Denials carry no Location, so
  # this leaves the 401/403 assertions unchanged.
  curl --silent --show-error --max-time 5 \
    --location \
    --header 'Sec-Fetch-Site: same-origin' \
    "${headers[@]}" \
    --url "http://${endpoint}/api/file?path=${path}" \
    --output "$output" \
    --write-out '%{http_code}'
}

log "building $image"
docker build \
  --build-arg DSH_UID="$smoke_uid" \
  --build-arg DSH_GID="$smoke_gid" \
  --build-arg DSH_WITH_PYTHON=1 \
  --build-arg DSH_WITH_CUA="$smoke_with_cua" \
  --build-arg DSH_WITH_BROWSER="$smoke_with_browser" \
  --tag "$image" .

log 'checking pinned dsh and non-root execution'
version_output=$(docker run --rm "$image" --version)
printf '%s\n' "$version_output"
[[ "$version_output" == *"$expected_version"* ]]
docker run --rm --interactive --entrypoint node "$image" - "$expected_version" <<'NODE'
const { existsSync, readFileSync, readdirSync } = require('node:fs')
const { join } = require('node:path')

const expectedVersion = process.argv[2]
const dshRoot = '/usr/local/lib/node_modules/@deepseek-ai/dsh'
const packages = []

function visit(directory) {
  const manifestPath = join(directory, 'package.json')
  if (existsSync(manifestPath)) {
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'))
    if (
      manifest.name === '@deepseek-ai/dsh'
      || manifest.name?.startsWith('@deepseek-ai/dsh-')
    ) {
      packages.push({ name: manifest.name, version: manifest.version, manifestPath })
    }
  }

  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    if (entry.isDirectory() && entry.name !== '.bin') visit(join(directory, entry.name))
  }
}

visit(dshRoot)
if (packages.length === 0) throw new Error(`no DSH packages found under ${dshRoot}`)

const mismatches = packages.filter(entry => entry.version !== expectedVersion)
if (mismatches.length > 0) {
  for (const entry of mismatches) {
    console.error(`${entry.name}: expected ${expectedVersion}, found ${entry.version} (${entry.manifestPath})`)
  }
  process.exit(1)
}
console.log(`verified ${packages.length} DSH packages at ${expectedVersion}`)
NODE
runtime_uid=$(docker run --rm --entrypoint id "$image" -u)
runtime_gid=$(docker run --rm --entrypoint id "$image" -g)
[[ "$runtime_uid" != 0 ]]
[[ "$runtime_uid" == "$smoke_uid" ]]
[[ "$runtime_gid" == "$smoke_gid" ]]
docker run --rm --entrypoint node "$image" -e \
  "const p=require(require.resolve('node-pty',{paths:['/usr/local/lib/node_modules/@deepseek-ai/dsh']})); if (!p.spawn) process.exit(1)"
docker run --rm --entrypoint node "$image" -e \
  "require('/usr/local/lib/node_modules/@deepseek-ai/dsh/node_modules/node-addon-require-builtin').requireBuiltin('internal/modules/esm/loader')"

log 'checking the Python toolchain is available in the workspace environment'
docker run --rm --entrypoint python3 "$image" --version
docker run --rm --entrypoint python "$image" --version

log 'checking invalid trusted-host configuration'
if docker run --rm \
  --env 'DSH_TRUSTED_HOSTS=invalid host' \
  "$image" web >/dev/null 2>&1; then
  log 'invalid DSH_TRUSTED_HOSTS was unexpectedly accepted'
  exit 1
fi
if docker run --rm \
  --env 'DSH_TRUSTED_HOSTS=https://invalid.example' \
  "$image" web >/dev/null 2>&1; then
  log 'non-authority DSH_TRUSTED_HOSTS entry was unexpectedly accepted'
  exit 1
fi

log 'checking the session store switch'
if docker run --rm \
  --env 'DSH_SESSION_STORE=invalid' \
  "$image" web >/dev/null 2>&1; then
  log 'invalid DSH_SESSION_STORE was unexpectedly accepted'
  exit 1
fi
default_store_dump=$(docker run --rm "$image" web --dump-config 2>/dev/null)
if grep -q 'id: session-persistence-sqlite' <<<"$default_store_dump"; then
  log 'the default session store unexpectedly used the SQLite provider'
  exit 1
fi
sqlite_store_dump=$(docker run --rm \
  --env 'DSH_SESSION_STORE=sqlite' \
  "$image" web --dump-config 2>/dev/null)
if ! grep -q 'id: session-persistence-sqlite' <<<"$sqlite_store_dump"; then
  log 'DSH_SESSION_STORE=sqlite did not compose the SQLite session provider'
  exit 1
fi

docker volume create "$volume" >/dev/null
if (( $(id -u) == 0 )); then
  chown "$runtime_uid:$runtime_gid" "$workspace_dir"
else
  chmod 0770 "$workspace_dir"
fi

log 'starting the Web profile on a published loopback port with trusted hosts'
docker run --detach \
  --name "$container" \
  --env 'HOME=/workspace' \
  --env "DSH_WITH_CUA=$smoke_with_cua" \
  --env "DSH_WITH_BROWSER=$smoke_with_browser" \
  --env 'DSH_TRUSTED_HOSTS=smoke.example,smoke-alt.example:8443' \
  --env 'DSH_HOST_PORT=3080' \
  --publish 127.0.0.1::3080 \
  --volume "$volume:/home/node/.dsh" \
  --volume "$workspace_dir:/workspace" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=512m \
  --shm-size 1g \
  "$image" >/dev/null

wait_for_web

if docker logs "$container" 2>&1 | grep -q 'opening the default browser'; then
  log 'container unexpectedly attempted to open a browser'
  exit 1
fi

# DSH_HOST_PORT makes the entrypoint advertise the loopback root, so the
# printed URL is the one a browser on the host can actually open.
if ! docker logs "$container" 2>&1 | grep -qE 'dsh web: http://127\.0\.0\.1:3080/\?token='; then
  log 'the printed URL did not advertise the published loopback port'
  docker logs "$container" >&2
  exit 1
fi

# The healthcheck probes the container's own address, which exercises the
# listener-bind-address path through the /api fence.
if ! docker exec "$container" dsh-healthcheck; then
  log 'the bundled healthcheck failed inside the container'
  exit 1
fi

docker exec "$container" test -w /home/node/.dsh
probe_path=/workspace/.dsh-smoke-probe
docker exec "$container" sh -c "printf smoke >$probe_path"
[[ "$(docker exec "$container" id -u)" != 0 ]]

if [[ "$smoke_with_cua" == 1 ]]; then
  log 'checking the native Computer Use desktop'
  docker exec "$container" xdpyinfo -display "${SMOKE_DISPLAY:-:99}" >/dev/null
  docker exec "$container" sh -c 'ps -ef | grep -q "[X]vfb"'
  if docker logs "$container" 2>&1 | grep -Eq 'cua-linux.*(failed to import|did not activate)'; then
    log 'the native Computer Use provider did not activate'
    docker logs "$container" >&2
    exit 1
  fi
  if [[ "$smoke_with_browser" == 1 ]]; then
    log 'checking Chromium in the CUA desktop'
    for _ in $(seq 1 30); do
      if docker exec "$container" sh -c 'ps -ef | grep -q "[c]hromium"'; then
        break
      fi
      sleep 0.5
    done
    docker exec "$container" sh -c 'ps -ef | grep -q "[c]hromium"'
  fi
fi

trusted_cookie=$(mint_cookie smoke.example)
[[ -n "$trusted_cookie" ]]
trusted_alt_cookie=$(mint_cookie smoke-alt.example:8443)
[[ -n "$trusted_alt_cookie" ]]

log 'checking the API fence and browser authentication'
unauthenticated_status=$(fetch_file '' '' '' "$workspace_dir/unauth.txt" "$probe_path")
[[ "$unauthenticated_status" == 401 ]]

loopback_status=$(fetch_file '' '' "$loopback_cookie" "$workspace_dir/loopback.txt" "$probe_path")
[[ "$loopback_status" == 200 ]]
grep -q smoke "$workspace_dir/loopback.txt"

trusted_status=$(fetch_file \
  smoke.example \
  http://smoke.example \
  "$trusted_cookie" \
  "$workspace_dir/trusted.txt" \
  "$probe_path")
[[ "$trusted_status" == 200 ]]
grep -q smoke "$workspace_dir/trusted.txt"

second_trusted_status=$(fetch_file \
  smoke-alt.example:8443 \
  https://smoke-alt.example:8443 \
  "$trusted_alt_cookie" \
  "$workspace_dir/second-trusted.txt" \
  "$probe_path")
[[ "$second_trusted_status" == 200 ]]
grep -q smoke "$workspace_dir/second-trusted.txt"

trusted_unauthenticated_status=$(fetch_file \
  smoke.example \
  http://smoke.example \
  '' \
  "$workspace_dir/trusted-unauth.txt" \
  "$probe_path")
[[ "$trusted_unauthenticated_status" == 401 ]]

untrusted_status=$(fetch_file \
  untrusted.example \
  https://untrusted.example \
  '' \
  "$workspace_dir/untrusted.txt" \
  "$probe_path")
[[ "$untrusted_status" == 403 ]]

mismatched_origin_status=$(fetch_file \
  smoke.example \
  https://untrusted.example \
  "$trusted_cookie" \
  "$workspace_dir/mismatched-origin.txt" \
  "$probe_path")
[[ "$mismatched_origin_status" == 403 ]]

log "Web UI is healthy at http://${endpoint}/"
