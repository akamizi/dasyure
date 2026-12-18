# Installing Dasyure

These instructions install Dasyure directly on a Debian 12 system. See
[DOCKER.md](DOCKER.md) for container and Docker Swarm deployment.

## Requirements

Install the compiler, build tools, and native libraries:

```sh
sudo apt update
sudo apt install \
  build-essential ca-certificates curl git gnat gprbuild unzip \
  libssl-dev zlib1g-dev libjansson-dev libmicrohttpd-dev \
  libcurl4-openssl-dev libxml2-dev libcmark-gfm-dev \
  libcmark-gfm-extensions-dev libmagickwand-6.q16-dev
```

Install [Alire](https://alire.ada.dev/) 2.1 or newer and make sure `alr` is in
`PATH`. Dasyure depends on `keystoreada` and `utilada` through Alire; the
native libraries above provide TLS, HTTP, XML, Jansson JSON, Markdown
rendering and image probing.

`dasyure.gpr` defaults to the ImageMagick 6 Q16 library names; set
`MAGICK_WAND_LINK`/`MAGICK_CORE_LINK` when only ImageMagick 7 is installed,
and `MHD_LIB` when libmicrohttpd is in a non-default directory.

## Build

From the source directory:

```sh
alr -n update
alr -n build --release
./bin/dasyure --version
```

The executable is written to `bin/dasyure`. Dasyure also reads the
`static/` tree relative to its working directory, so install both:

```sh
sudo install -m 0755 bin/dasyure /usr/local/bin/dasyure
sudo install -d -m 0755 /usr/local/share/dasyure
sudo cp -a static /usr/local/share/dasyure/
```

## Create the service account

The service does not need root privileges:

```sh
sudo groupadd --system dasyure
sudo useradd --system --gid dasyure \
  --home-dir /var/lib/dasyure --create-home \
  --shell /usr/sbin/nologin dasyure
sudo install -d -o dasyure -g dasyure \
  -m 0750 /var/lib/dasyure
```

## Initialize the instance

The target basedir must not already exist. Its parent must be writable by the
service account:

```sh
sudo -u dasyure /usr/local/bin/dasyure \
  init /var/lib/dasyure/data
```

The command asks for:

- `address`: the local bind address. Use `127.0.0.1` behind a reverse proxy on
  the same host, or `0.0.0.0` when the proxy reaches another interface.
- `port`: the local HTTP port, normally `8001`.
- `host`: the public fully qualified domain name, for example
  `social.example.net`. It is not the bind address.
- `prefix`: normally empty.
- `admin email`: optional.

The generated configuration is
`/var/lib/dasyure/data/server.json`. The complete reference configuration is
available as `etc/server.json.example` in the source tree.

Create the first user:

```sh
sudo -u dasyure /usr/local/bin/dasyure \
  adduser /var/lib/dasyure/data admin
```

The command prints the generated password once. Store it before continuing.

## Run manually

Static files are served from the working directory:

```sh
cd /usr/local/share/dasyure
sudo -u dasyure /usr/local/bin/dasyure \
  httpd /var/lib/dasyure/data
```

The process stays in the foreground and logs to standard output.

## Run with systemd

Install the supplied unit:

```sh
sudo install -m 0644 etc/dasyure.service \
  /etc/systemd/system/dasyure.service
sudo systemctl daemon-reload
sudo systemctl enable --now dasyure
sudo systemctl status dasyure
```

Follow its logs with:

```sh
journalctl -u dasyure -f
```

## Reverse proxy

Dasyure currently serves plain HTTP. An Internet-facing ActivityPub instance
must be placed behind an HTTPS reverse proxy. Forward the original `Host`
header, and configure `host` and `protocol` in `server.json` with their public
values. Do not set `host` to `localhost`, an IP address, or the container name.

After changing configuration, restart the service:

```sh
sudo systemctl restart dasyure
```

## Upgrade

Back up the entire basedir first, install the new executable and static files,
then run:

```sh
sudo -u dasyure /usr/local/bin/dasyure \
  upgrade /var/lib/dasyure/data
sudo systemctl restart dasyure
```

From Stabbypossum the data directory is read as it is: no conversion, no
`init` or `adduser`, and no need to move the basedir or change the domain.
Stop the old service, back up the basedir, install the `dasyure` executable
and the new `static/` tree, and point the unit at the same data directory.
Set `DASYURE_BASEDIR` and `DASYURE_CONFIG` in the unit (the old
`STABBYPOSSUM_BASEDIR`/`STABBYPOSSUM_CONFIG` names are accepted as fallbacks)
and pass the data directory on the command line if it stays where it was.
Existing passwords, sessions, posts and keys are preserved; old
`/static/stabbypossum/...`, login and `/api/v1/stabbypossum/...` URLs keep
working through compatibility redirects/handlers. See [MIGRATION.md](MIGRATION.md)
for the full procedure and rollback notes, and [DOCKER.md](DOCKER.md) for
containers (the examples use `akamizi/dasyure:latest`, built or published from
this repository).

The filesystem is the database. A consistent backup of
`/var/lib/dasyure/data` is therefore the instance backup.
