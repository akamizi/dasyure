# Installing Stabbypossum

These instructions install Stabbypossum directly on a Debian 12 system. See
[DOCKER.md](DOCKER.md) for container and Docker Swarm deployment.

## Requirements

Install the compiler, build tools, and native libraries:

```sh
sudo apt update
sudo apt install \
  build-essential ca-certificates curl git gnat gprbuild \
  libssl-dev unzip zlib1g-dev
```

Install [Alire](https://alire.ada.dev/) 2.1 or newer and make sure `alr` is in
`PATH`. Stabbypossum currently depends on Ada Web Server through Alire.

The Alire manifest sets Ada Web Server to use OpenSSL sockets. This is required
for outbound federation calls such as WebFinger, actor fetches, and inbox
delivery to HTTPS endpoints.

## Build

From the source directory:

```sh
alr -n update
alr -n build --release
./bin/stabbypossum --version
```

The executable is written to `bin/stabbypossum`. Stabbypossum also reads the
`static/` tree relative to its working directory, so install both:

```sh
sudo install -m 0755 bin/stabbypossum /usr/local/bin/stabbypossum
sudo install -d -m 0755 /usr/local/share/stabbypossum
sudo cp -a static /usr/local/share/stabbypossum/
```

## Create the service account

The service does not need root privileges:

```sh
sudo groupadd --system stabbypossum
sudo useradd --system --gid stabbypossum \
  --home-dir /var/lib/stabbypossum --create-home \
  --shell /usr/sbin/nologin stabbypossum
sudo install -d -o stabbypossum -g stabbypossum \
  -m 0750 /var/lib/stabbypossum
```

## Initialize the instance

The target basedir must not already exist. Its parent must be writable by the
service account:

```sh
sudo -u stabbypossum /usr/local/bin/stabbypossum \
  init /var/lib/stabbypossum/data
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
`/var/lib/stabbypossum/data/server.json`. The complete reference configuration is
available as `etc/server.json.example` in the source tree.

Create the first user:

```sh
sudo -u stabbypossum /usr/local/bin/stabbypossum \
  adduser /var/lib/stabbypossum/data admin
```

The command prints the generated password once. Store it before continuing.

## Run manually

Static files are served from the working directory:

```sh
cd /usr/local/share/stabbypossum
sudo -u stabbypossum /usr/local/bin/stabbypossum \
  httpd /var/lib/stabbypossum/data
```

The process stays in the foreground and logs to standard output.

## Run with systemd

Install the supplied unit:

```sh
sudo install -m 0644 etc/stabbypossum.service \
  /etc/systemd/system/stabbypossum.service
sudo systemctl daemon-reload
sudo systemctl enable --now stabbypossum
sudo systemctl status stabbypossum
```

Follow its logs with:

```sh
journalctl -u stabbypossum -f
```

## Reverse proxy

Stabbypossum currently serves plain HTTP. An Internet-facing ActivityPub instance
must be placed behind an HTTPS reverse proxy. Forward the original `Host`
header, and configure `host` and `protocol` in `server.json` with their public
values. Do not set `host` to `localhost`, an IP address, or the container name.

After changing configuration, restart the service:

```sh
sudo systemctl restart stabbypossum
```

## Upgrade

Back up the entire basedir first, install the new executable and static files,
then run:

```sh
sudo -u stabbypossum /usr/local/bin/stabbypossum \
  upgrade /var/lib/stabbypossum/data
sudo systemctl restart stabbypossum
```

From a release before 1.0.0 the data directory is read as it is. Install
`stabbypossum` in place of the old executable, set `STABBYPOSSUM_BASEDIR`
and `STABBYPOSSUM_CONFIG` in the unit, and pass the data directory on the
command line if it stays where it was. See `DOCKER.md` for containers; the image is
`loweel/stabbypossum:latest` on Docker Hub (https://hub.docker.com/r/loweel/stabbypossum).

The filesystem is the database. A consistent backup of
`/var/lib/stabbypossum/data` is therefore the instance backup.
