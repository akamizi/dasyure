# Dasyure with Docker

ActivityPub server, federates with Mastodon, GoToSocial, Pleroma and the rest.

`akamizi/dasyure:latest` on Docker Hub (https://hub.docker.com/r/akamizi/dasyure) — amd64, port `8001`,
runs as UID/GID `10001`.

Before you start: a domain pointing at this machine (`social.example.com`
below), and a reverse proxy for TLS.

## 1. Create the instance

```sh
sudo install -d -o 10001 -g 10001 -m 0750 /srv/dasyure

docker run --rm -it --user 10001:10001 \
  -v /srv/dasyure:/var/lib/dasyure \
  akamizi/dasyure:latest init /var/lib/dasyure/data
```

It will do some questions.

Answer:

- **Network address**: `0.0.0.0`
- **Network port**: `8001`
- **Host name**: `social.example.com` — your public domain, final
- **URL prefix**: empty
- **Admin email**: optional

## 2. Run it again, this time with no question asked.

```sh
docker run -d --name dasyure --restart unless-stopped \
  --read-only --user 10001:10001 --cap-drop ALL \
  --security-opt no-new-privileges --tmpfs /tmp:size=16m,mode=1777 \
  -p 8001:8001 \
  -v /srv/dasyure:/var/lib/dasyure \
  -e ADMIN_USER=admin \
  -e ADMIN_PASSWORD='choose-a-password' \
  akamizi/dasyure:latest

docker logs -f dasyure
```

## 3. HTTPS in front

Caddy:

```
social.example.com {
	reverse_proxy 127.0.0.1:8001
}
```

nginx — keep all three headers:

```nginx
location / {
	proxy_pass http://127.0.0.1:8001;
	proxy_set_header Host $host;
	proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
	proxy_set_header X-Forwarded-Proto $scheme;
}
```

## 4. Log in

```
https://social.example.com/admin/admin
         ^ domain            ^ user  ^ control panel
```

Do step 3 first: the session cookie is `Secure`, so over plain HTTP the login
form keeps coming back.

Then add `"admin_account": "admin"` to `/srv/dasyure/data/server.json` and:

```sh
docker restart dasyure
```

You are `@admin@social.example.com`.

## Update

```sh
docker pull akamizi/dasyure:latest
docker rm -f dasyure
# same docker run as step 2
```

Back up `/srv/dasyure`.

On a release that changes the on-disk layout, with the container stopped:

```sh
docker run --rm -it --user 10001:10001 \
  -v /srv/dasyure:/var/lib/dasyure \
  akamizi/dasyure:latest upgrade /var/lib/dasyure/data
```

## Build it yourself

The image is a static binary in a `FROM scratch` layer: nothing is compiled
on the machine that runs it. Two builds, in this order. The builder carries
the static C libraries and the Alire crates; the second adds `dasyure` and
the pages it serves.

```sh
docker build -f Dockerfile.builder.amd64 -t akamizi/dasyure-builder:app-v2-amd64 .
docker build -f Dockerfile.amd64 -t akamizi/dasyure:latest .
```

The app build takes a few minutes on a laptop; `--build-arg JOBS=2` leaves
the other cores alone. On aarch64 use `Dockerfile.builder.arm64` and
`Dockerfile.arm64` instead, and the `-arm64` builder tag: each Dockerfile
refuses an image of the wrong architecture at its first step.

`docker build -f Dockerfile.amd64 --target test` builds a Debian image with
the same binary among tools (a shell, curl, strace) for smoke tests, and
`--target unittests` runs the test suite inside the builder without
touching the host.

The builder goes up by hand the first time, and never again until its tag
changes; the application image belongs to the workflow:

```sh
docker login
docker push akamizi/dasyure-builder:app-v2-amd64
```

`.github/workflows/publish.yml` does the rest on a push to `master`. It builds
a builder only when that tag is missing from the registry, builds both
architectures on runners of their own (each Dockerfile compiles its own tree,
so one runner cannot cross-build for the other), runs
`scripts/image-smoke.sh` against each image — a fresh volume, the `init` of
step 1, the hardened `docker run` of step 2, and every page the service worker
precaches — and pushes only if that passes. The two images are then joined into
one manifest, so `latest` pulls on amd64 and arm64 alike. A tag named
`1.4.34-*` publishes the same image under that name too; `latest` moves only
on a push to `master`. Two repository secrets are needed: `DOCKERHUB_USERNAME`
and `DOCKERHUB_TOKEN`, an access token with Read & Write.

Pushing `akamizi/dasyure:latest` by hand replaces that manifest with whatever
architecture the pushing machine has. Use a release tag, or `docker buildx
imagetools create`, if you ever have to do it.

The modes of the pages are normalized in the build step: they are read by
UID 10001, and a checkout made under `umask 0027` would otherwise hand the
image files only root can read, leaving every static asset answering 404.

## Docker Swarm

One replica only.

```sh
sudo install -d -o 10001 -g 10001 -m 0750 /srv/dasyure/data
sudo install -d -o root  -g root  -m 0755 /srv/dasyure/config
docker node update --label-add dasyure=true NODE_NAME
docker network create --driver overlay --attachable traefik_public

docker run --rm -it --user 10001:10001 \
  -v /srv/dasyure/data:/var/lib/dasyure \
  akamizi/dasyure:latest init /var/lib/dasyure/data

sudo cp /srv/dasyure/data/data/server.json /srv/dasyure/config/server.json
sudo chmod 0644 /srv/dasyure/config/server.json
```

`dasyure.yml` — set your domain in the router rule, and the two paths at the
bottom:

```yaml
version: "3.8"

services:
  dasyure:
    image: akamizi/dasyure:latest
    environment:
      DASYURE_BASEDIR: /var/lib/dasyure/data
      DASYURE_CONFIG: /etc/dasyure/server.json
      ADMIN_USER: ${ADMIN_USER:-admin}
      ADMIN_PASSWORD: ${ADMIN_PASSWORD}
    volumes:
      - type: volume
        source: dasyure-data
        target: /var/lib/dasyure
      - type: volume
        source: dasyure-config
        target: /etc/dasyure
        read_only: true
    networks:
      - dasyure
      - traefik_public
    user: "10001:10001"
    tmpfs:
      - /tmp:size=16m,mode=1777
    cap_drop:
      - ALL
    security_opt:
      - no-new-privileges:true
    stop_grace_period: 30s
    healthcheck:
      test: ["CMD", "dasyure", "state", "/var/lib/dasyure/data"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    deploy:
      replicas: 1
      labels:
        - "traefik.enable=true"
        - "traefik.docker.network=traefik_public"
        - "traefik.http.routers.dasyure.rule=Host(`social.example.com`)"
        - "traefik.http.routers.dasyure.entrypoints=web"
        - "traefik.http.routers.dasyure.service=dasyure-svc"
        - "traefik.http.services.dasyure-svc.loadbalancer.server.port=8001"
      placement:
        constraints:
          - node.labels.dasyure == true
      restart_policy:
        condition: on-failure
        delay: 5s
        max_attempts: 5
        window: 60s
      update_config:
        parallelism: 1
        order: stop-first
        failure_action: rollback

networks:
  dasyure:
    driver: overlay
  traefik_public:
    external: true

volumes:
  dasyure-data:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: /srv/dasyure/data
  dasyure-config:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: /srv/dasyure/config
```

```sh
export ADMIN_USER=admin
export ADMIN_PASSWORD='choose-a-password'

docker stack deploy --compose-file dasyure.yml --resolve-image always dasyure
docker service logs -f dasyure_dasyure
docker service update --force dasyure_dasyure   # after editing server.json
```

On NFS, mount the two exports at those paths. The data export needs working
POSIX rename, link, locking and fsync.

## Migrating from Stabbypossum

The data is read as it is: no migration, no `upgrade` run. Names outside
the data changed: the image used by these examples is `akamizi/dasyure:latest`
(build or publish it from this repository, or substitute your own image), the
variables are `DASYURE_BASEDIR` and `DASYURE_CONFIG`, the executable is
`dasyure`, and the default basedir is `/var/lib/dasyure/data`. The old
Stabbypossum variable names `STABBYPOSSUM_BASEDIR`, `STABBYPOSSUM_CONFIG` and
`STABBYPOSSUM_BUILD` are still read as fallbacks, old static URLs
`/static/stabbypossum/...` redirect to `/static/dasyure/...`, and the old
login and API paths keep working. See [MIGRATION.md](MIGRATION.md) for the
complete compatibility list and data guarantees.

An image without a command looks for the data under
`/var/lib/dasyure/data`. A stack that mounts the old data somewhere else
must say where, or the server finds no `server.json` and stops. The
service, its volumes, networks and labels keep their names. In the stack,
with `OLD` the directory the data is mounted on:

```yaml
    image: akamizi/dasyure:latest
    command: ["httpd", "/var/lib/OLD/data"]
    environment:
      DASYURE_BASEDIR: /var/lib/OLD/data
      DASYURE_CONFIG: /etc/OLD/server.json
    healthcheck:
      test: ["CMD", "dasyure", "state", "/var/lib/OLD/data"]
```

`docker service rollback SERVICE` goes back to the old image and settings
in one step. Likes and boosts given while the new release ran are not seen
by the old one.
