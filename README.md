# dsh-docker

A minimal Docker deployment for
[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness).

This is an unofficial community project. DeepSeek Harness is currently a
developer preview, so upstream changes may require image updates.
The project follows the upstream
[DeepSeek Harness brand usage guidelines](https://github.com/deepseek-ai/deepseek-harness/blob/master/BRAND_GUIDELINES.md).

## Features

- Runs as a non-root user and persists Harness state across container
  recreation.
- Mounts a configurable host directory as the `/workspace` root and sets
  `HOME=/workspace`, so the directory picker starts in writable space.
- Runs with a read-only root filesystem: only the state volume, the workspace
  bind, and a `noexec` `/tmp` tmpfs are writable. `/dev/shm` is sized at 1 GB
  for tools that need shared memory.
- Matches the host UID/GID on Linux (Docker path) to preserve workspace file
  ownership.
- Supports additional trusted browser authorities through
  `DSH_TRUSTED_HOSTS`.
- Ships a full Python toolchain (`python3`, `pip`, `venv`, plus `python`/`pip`
  aliases) in the image, so agents can run Python inside the bind-mounted
  workspaces. Control it with `DSH_WITH_PYTHON`.
- Can switch session history to SQLite with `DSH_SESSION_STORE=sqlite`,
  importing existing JSONL history on first open.
- Publishes the service on host loopback by default and includes health checks
  and automatic restart handling.
- Binds dsh to the container's own network address (dsh rejects wildcard
  binds) and publishes that single port on host loopback, so no port-forwarding
  helper process is involved.
- Runs rootless under Podman with a `keep-id` user mapping and a
  SELinux-labelled workspace through `compose.podman.yaml`.
- Runs native Computer Use on Linux with a private Xvfb + Openbox desktop,
  D-Bus/AT-SPI, and the Cua Driver provider. Disable it with `DSH_WITH_CUA=0`.
- Optionally installs Chromium as a normal X11 application inside the CUA
  desktop with `DSH_WITH_BROWSER=1`.

## Requirements

- Docker Engine with Docker Compose v2, or
- Podman 4.5+ with `podman-compose` 1.6.0+ for rootless deployment

## Usage

```sh
cp .env.example .env
```

The `.env` file is required: compose validates `DSH_HOST_PORT` at config
time and refuses to start the container without it. The provider variables
in the file remain optional.

On Docker Desktop:

```sh
docker compose up --detach --build
```

On Linux, set `DSH_UID` and `DSH_GID` in `.env` to the output of `id -u`
and `id -g`, so files created in the bind-mounted workspace remain
accessible (the values in `.env.example` are only correct if they match):

```sh
sed -i "s/^DSH_UID=.*/DSH_UID=$(id -u)/; s/^DSH_GID=.*/DSH_GID=$(id -g)/" .env
docker compose up --detach --build
```

Open <http://localhost:3080>, then select a workspace under `/workspace`. The
local `./workspaces` directory is mounted there by default.

Configure a model provider in the Web UI, or set the optional provider
variables in `.env`.

Common commands:

```sh
docker compose logs --follow dsh  # Follow service logs
docker compose down               # Stop without deleting state
./scripts/smoke-test.sh            # CUA image, no Chromium
SMOKE_WITH_BROWSER=1 ./scripts/smoke-test.sh  # also build and check Chromium
SMOKE_WITH_CUA=0 ./scripts/smoke-test.sh      # minimal image, no desktop
```

### Rootless Podman

The `compose.podman.yaml` overlay runs the same image rootless. It maps the
invoking host user to the image's UID/GID 1000 with `keep-id`, so the
bind-mounted workspace stays writable without changing ownership on the host.
It also applies a private SELinux label (`:Z`) to the workspace; the label is
ignored on hosts without SELinux.

```sh
podman info --format '{{.Host.Security.Rootless}}'  # must print true
podman-compose version                              # must be 1.6.0 or newer
cp .env.example .env
podman-compose -f compose.yaml -f compose.podman.yaml up --detach --build
```

Use the `podman-compose` command directly: `podman compose` may delegate to an
installed Docker Compose instead. The overlay sets `x-podman.in_pod: false`
because `keep-id` cannot be combined with `--pod`.

The Podman overlay fixes the image at UID/GID 1000; `DSH_UID` and `DSH_GID`
in `.env` apply only to the Docker path. Point `DSH_WORKSPACES` at a directory
dedicated to this deployment, because `:Z` relabels it on SELinux hosts.

Stop the stack without deleting state with:

```sh
podman-compose -f compose.yaml -f compose.podman.yaml down
```

### Native Computer Use (Linux)

`DSH_WITH_CUA=1` (the default) starts a private X11 desktop before dsh: Xvfb,
Openbox, a D-Bus session, AT-SPI, and the
`@deepseek-ai/dsh-experimental-computer-use-cua-driver-native` provider. The
entrypoint writes a profile overlay that mounts the computer-use registry and
the Linux provider directly; the shipped Web composition only does this for
macOS and Windows. The macOS/Windows CUA UI stays disabled, so `DSH_WITH_CUA`
is the switch.

Cua Driver operates windows, screenshots, the mouse, and the keyboard directly
through X11 and AT-SPI. This deployment does not install Playwright and does
not configure a browser debugging/CDP endpoint.

The image bakes the provider into the default `web` profile. If the
`dsh_home` volume predates it, the entrypoint installs the provider on first
start, which needs network access once. A model route that accepts image input
is required for screenshots.

The desktop is private to the container. No VNC port is published; the only
published port remains the Web UI on host loopback. Set `DSH_WITH_CUA=0` to
restore the previous minimal image.

### Optional Chromium

`DSH_WITH_BROWSER=1` requires `DSH_WITH_CUA=1` and rebuilds the image with
Debian Chromium. The entrypoint starts Chromium as an ordinary X11 window on
the CUA desktop; the agent operates it through native Computer Use like any
other application.

```sh
sed -i 's/^DSH_WITH_BROWSER=.*/DSH_WITH_BROWSER=1/' .env
docker compose up --detach --build
```

Chromium runs with `--no-sandbox` because the service drops all capabilities
and enables `no-new-privileges`. That weakens the browser sandbox; treat pages
the agent visits as potentially hostile. The browser profile is stored under
`/home/node/.dsh/chromium` on the state volume.

This is native Computer Use, not Playwright. No separate browser-automation MCP
server is installed and no remote debugging port is exposed.

## Configuration

The main settings in `.env` are:

| Variable | Purpose | Default |
| --- | --- | --- |
| `DSH_HOST_PORT` | Host loopback port a browser opens | `3080` |
| `DSH_WEB_PORT` | Port dsh listens on inside the container (the published port maps to it) | `3080` |
| `DSH_WEB_HOST` | Concrete container address dsh binds; empty detects the container's own address | empty |
| `DSH_PUBLIC_URL` | URL dsh advertises for the browser (display only; grants no trust) | `http://127.0.0.1:$DSH_HOST_PORT/` |
| `DSH_WORKSPACES` | Host directory mounted at `/workspace` | `./workspaces` |
| `DSH_TRUSTED_HOSTS` | Extra browser authorities accepted by dsh | empty |
| `DSH_SESSION_STORE` | Session history backend: `jsonl`, or `sqlite` to import existing history into SQLite on first open | `jsonl` |
| `DSH_UID`, `DSH_GID` | Container user and group IDs | `1000` |
| `DSH_WITH_PYTHON` | Keep a full Python toolchain (`python3`, `pip`, `venv`, plus `python`/`pip` aliases) in the image so agents can run Python inside the workspaces (`1` to keep, `0` to strip it out) | `1` |
| `DSH_WITH_CUA` | Install and start the Linux Xvfb + Openbox + AT-SPI desktop and the native Cua Driver Computer Use provider (`1` on, `0` off) | `1` |
| `DSH_WITH_BROWSER` | Install Chromium and launch it inside the CUA desktop; requires `DSH_WITH_CUA=1` | `0` |
| `DSH_DESKTOP_DISPLAY` | X11 display name used by the CUA desktop | `:99` |
| `DSH_DESKTOP_WIDTH`, `DSH_DESKTOP_HEIGHT`, `DSH_DESKTOP_DEPTH` | Xvfb screen geometry | `1920`, `1080`, `24` |
| `DEEPSEEK_API_KEY` | Optional provider API key | empty |

`DSH_TRUSTED_HOSTS` accepts comma-separated `host` or `host:port` values. Do
not include schemes, paths, or wildcards. The entrypoint forwards the entries
to dsh as `--trusted-host` flags, extending the loopback-only `/api`
host/origin fence. The fence controls reachability only; dsh additionally
requires its launch-token browser session (the URL dsh prints at startup)
before any API request is served, including from trusted hosts.

### Session storage

`DSH_SESSION_STORE` selects the session history backend. The default `jsonl`
keeps one history per Session under `sessions/` on the `dsh_home` volume.
Setting it to `sqlite` makes the entrypoint write an overlay to
`dsh-docker-session-store.yml` on the `dsh_home` volume and pass it to dsh with
`--patch`, swapping in `@deepseek-ai/dsh-session-persistence-sqlite`. The
database lands at `sessions/.segments/sessions.sqlite` on the same volume and
existing JSONL histories are imported on first open; the database also exposes
`session_*` views for read-only SQL queries while dsh runs.

The choice is per storage root and effectively one-way: the retained JSONL
files keep only the prefix that existed at import time, and every process using
the volume must run the same backend. Back up or move the whole `sessions`
directory (including `.segments`) with the container stopped.

The service is published on host loopback only, by default on port 3080. dsh
itself binds the container's own network address, so the published port is the
only way in; the healthcheck probes that container address directly. To use it
on a remote Docker host, forward the published port over SSH:

```sh
ssh -N -L 3080:127.0.0.1:3080 user@your-server
```

See [SECURITY.md](SECURITY.md) before exposing the service through any other
access layer.

## License

MIT. DeepSeek Harness is licensed separately by its upstream project.
