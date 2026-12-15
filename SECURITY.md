# Security policy

Report vulnerabilities through GitHub's private security advisory flow rather
than a public issue. Include the affected version, reproduction steps, and
expected impact.

DeepSeek Harness can execute commands and access mounted files. Treat it as a
local control plane:

- Keep the published port bound to `127.0.0.1`.
- dsh listens on the container's own network address, so that port is
  reachable from the compose network as well as through the published
  loopback port. Do not attach untrusted containers to that network.
- Use an authenticated access layer for remote access.
- Do not treat `DSH_TRUSTED_HOSTS` as authentication. It extends the `/api`
  host/origin fence; dsh's launch-token browser session still gates every API
  request, including from trusted hosts.
- Protect the printed launch-token URL. Whoever holds it can mint browser
  sessions for the authorities they can reach.
- Do not mount the Docker socket, host root, or an entire home directory.
- Do not attach untrusted containers to the service network.
- Use narrowly scoped, revocable provider credentials.
- Native Computer Use controls the container's X11 desktop. The desktop is not
  published over VNC and must stay inside the container. With
  `DSH_WITH_BROWSER=1`, Chromium runs with `--no-sandbox`; treat pages the
  agent visits as potentially hostile.

The container runs as a non-root user with dropped capabilities and
`no-new-privileges`. These controls reduce impact, but they do not make hostile
code safe or hide credentials from commands executed by the agent.
