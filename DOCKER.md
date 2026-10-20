# Stabbypossum with Docker

ActivityPub server, federates with Mastodon, GoToSocial, Pleroma and the rest.

`loweel/stabbypossum:latest` — amd64, port `8001`, runs as UID/GID `10001`.

Before you start: a domain pointing at this machine (`social.example.com`
below), and a reverse proxy for TLS.

## 1. Create the instance

```sh
sudo install -d -o 10001 -g 10001 -m 0750 /srv/stabbypossum

docker run --rm -it --user 10001:10001 \
  -v /srv/stabbypossum:/var/lib/stabbypossum \
  loweel/stabbypossum:latest init /var/lib/stabbypossum/data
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
docker run -d --name stabbypossum --restart unless-stopped \
  --read-only --user 10001:10001 --cap-drop ALL \
  --security-opt no-new-privileges --tmpfs /tmp:size=16m,mode=1777 \
  -p 8001:8001 \
  -v /srv/stabbypossum:/var/lib/stabbypossum \
  -e ADMIN_USER=admin \
  -e ADMIN_PASSWORD='choose-a-password' \
  loweel/stabbypossum:latest

docker logs -f stabbypossum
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

Then add `"admin_account": "admin"` to `/srv/stabbypossum/data/server.json` and:

```sh
docker restart stabbypossum
```

You are `@admin@social.example.com`.

## Update

```sh
docker pull loweel/stabbypossum:latest
docker rm -f stabbypossum
# same docker run as step 2
```

Back up `/srv/stabbypossum`.

On a release that changes the on-disk layout, with the container stopped:

```sh
docker run --rm -it --user 10001:10001 \
  -v /srv/stabbypossum:/var/lib/stabbypossum \
  loweel/stabbypossum:latest upgrade /var/lib/stabbypossum/data
```

## Docker Swarm

One replica only.

```sh
sudo install -d -o 10001 -g 10001 -m 0750 /srv/stabbypossum/data
sudo install -d -o root  -g root  -m 0755 /srv/stabbypossum/config
docker node update --label-add stabbypossum=true NODE_NAME
docker network create --driver overlay --attachable traefik_public

docker run --rm -it --user 10001:10001 \
  -v /srv/stabbypossum/data:/var/lib/stabbypossum \
  loweel/stabbypossum:latest init /var/lib/stabbypossum/data

sudo cp /srv/stabbypossum/data/data/server.json /srv/stabbypossum/config/server.json
sudo chmod 0644 /srv/stabbypossum/config/server.json
```

`stabbypossum.yml` — set your domain in the router rule, and the two paths at the
bottom:

```yaml
version: "3.8"

services:
  stabbypossum:
    image: loweel/stabbypossum:latest
    environment:
      STABBYPOSSUM_BASEDIR: /var/lib/stabbypossum/data
      STABBYPOSSUM_CONFIG: /etc/stabbypossum/server.json
      ADMIN_USER: ${ADMIN_USER:-admin}
      ADMIN_PASSWORD: ${ADMIN_PASSWORD}
    volumes:
      - type: volume
        source: stabbypossum-data
        target: /var/lib/stabbypossum
      - type: volume
        source: stabbypossum-config
        target: /etc/stabbypossum
        read_only: true
    networks:
      - stabbypossum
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
      test: ["CMD", "stabbypossum", "state", "/var/lib/stabbypossum/data"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    deploy:
      replicas: 1
      labels:
        - "traefik.enable=true"
        - "traefik.docker.network=traefik_public"
        - "traefik.http.routers.stabbypossum.rule=Host(`social.example.com`)"
        - "traefik.http.routers.stabbypossum.entrypoints=web"
        - "traefik.http.routers.stabbypossum.service=stabbypossum-svc"
        - "traefik.http.services.stabbypossum-svc.loadbalancer.server.port=8001"
      placement:
        constraints:
          - node.labels.stabbypossum == true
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
  stabbypossum:
    driver: overlay
  traefik_public:
    external: true

volumes:
  stabbypossum-data:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: /srv/stabbypossum/data
  stabbypossum-config:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: /srv/stabbypossum/config
```

```sh
export ADMIN_USER=admin
export ADMIN_PASSWORD='choose-a-password'

docker stack deploy --compose-file stabbypossum.yml --resolve-image always stabbypossum
docker service logs -f stabbypossum_stabbypossum
docker service update --force stabbypossum_stabbypossum   # after editing server.json
```

On NFS, mount the two exports at those paths. The data export needs working
POSIX rename, link, locking and fsync.

## Coming from Xenomorph

Before 1.0.0 this server was called Xenomorph. The data is read as it is:
no migration, no `upgrade` run. What changed is the outside:

| before | now |
|---|---|
| image `loweel/xenomorph:latest` | image `loweel/stabbypossum:latest` |
| `XENOMORPH_BASEDIR` | `STABBYPOSSUM_BASEDIR` |
| `XENOMORPH_CONFIG` | `STABBYPOSSUM_CONFIG` |
| executable `xenomorph` | executable `stabbypossum` |
| default basedir `/var/lib/xenomorph/data` | default basedir `/var/lib/stabbypossum/data` |

The old variables are not read any more. An image without a command looks
for the data under `/var/lib/stabbypossum/data`: on an existing stack that
mounts it at `/var/lib/xenomorph`, say where it is, or the server finds no
`server.json` and stops. The service, its volumes, networks and labels can
keep their old names. The four lines that change in an existing stack:

```yaml
    image: loweel/stabbypossum:latest
    command: ["httpd", "/var/lib/xenomorph/data"]
    environment:
      STABBYPOSSUM_BASEDIR: /var/lib/xenomorph/data
      STABBYPOSSUM_CONFIG: /etc/xenomorph/server.json
    healthcheck:
      test: ["CMD", "stabbypossum", "state", "/var/lib/xenomorph/data"]
```

`docker service rollback xenomorph_xenomorph` goes back to the old image and
settings in one step. Likes and boosts given while the new release ran are
not seen by the old one.
