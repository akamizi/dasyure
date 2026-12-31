#!/usr/bin/env bash

# One image, run the way DOCKER.md tells a new user to run it: a fresh data
# directory created by `init` on a volume only UID 10001 may write, then the
# hardened `docker run --read-only ...` of step 2, then the requests a browser
# makes first.  It is the gate in front of the registry push: an image whose
# pages answer 404, or whose healthcheck never turns healthy, must not ship.
#
# The assets it asks for are the ones the service worker precaches, read from
# static/dasyure/sw.js in the tree being built.  A page listed there and
# missing from the image is exactly the failure this script exists to catch,
# so the list is not repeated here where it could drift.
#
#   ./scripts/image-smoke.sh <image>[:<tag>]
#
# Nothing outside the temporary volume and the published port is touched.

set -euo pipefail

image=${1:?usage: image-smoke.sh <image>[:<tag>]}

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
suffix=$$
volume="dasyure-smoke-${suffix}"
container="dasyure-smoke-${suffix}"
port=${DASYURE_SMOKE_PORT:-18001}
base="http://127.0.0.1:${port}"

failed=0

cleanup () {
   docker rm -f "${container}" >/dev/null 2>&1 || true
   docker volume rm "${volume}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail () {
   echo "FAIL $*" >&2
   failed=$((failed + 1))
}

# Status of a GET, or 000 when curl could not connect at all.
status () {
   curl -s -o /dev/null -m 10 -w '%{http_code}' "${base}$1" || echo 000
}

echo "smoke: ${image} on port ${port}"

docker volume create "${volume}" >/dev/null

# The image is FROM scratch and has no shell: the volume is made writable for
# UID 10001 by a throwaway container that does.
docker run --rm -v "${volume}:/v" alpine:3 chown -R 10001:10001 /v

# `init` refuses a data directory that already exists, which a fresh volume
# does not have.
printf '0.0.0.0\n8001\nlocalhost\n\n\n' |
   docker run --rm -i --user 10001:10001 -v "${volume}:/var/lib/dasyure" \
      "${image}" init /var/lib/dasyure/data >/dev/null

docker run -d --name "${container}" \
   --read-only --user 10001:10001 --cap-drop ALL \
   --security-opt no-new-privileges --tmpfs /tmp:size=16m,mode=1777 \
   -p "127.0.0.1:${port}:8001" \
   -v "${volume}:/var/lib/dasyure" \
   "${image}" >/dev/null

# The healthcheck reads the data store and the image sets a 10 s start period,
# so healthy is the first thing that can be true.
health=starting
for _ in $(seq 1 60); do
   health=$(docker inspect --format '{{.State.Health.Status}}' "${container}" 2>/dev/null || echo missing)
   [ "${health}" = healthy ] && break
   sleep 2
done

if [ "${health}" != healthy ]; then
   fail "healthcheck is '${health}' after 120 s"
   docker logs "${container}" >&2 || true
fi

# The pages, from the service worker's own precache list.
precache=$(sed -n '/PRECACHE = \[/,/\]/p' "${root}/static/dasyure/sw.js" | grep -o '"/[^"]*"' | tr -d '"')

if [ -z "${precache}" ]; then
   fail "no precache list found in static/dasyure/sw.js"
fi

for path in ${precache}; do
   code=$(status "${path}")
   if [ "${code}" = 200 ]; then
      echo "  ok   ${path}"
   else
      fail "${path} answered ${code}, expected 200"
   fi
done

# What the image promises beyond the pages: a node that answers, and the old
# static prefix still moving to the new one.
for path in / /health /.well-known/nodeinfo; do
   code=$(status "${path}")
   if [ "${code}" = 200 ]; then
      echo "  ok   ${path}"
   else
      fail "${path} answered ${code}, expected 200"
   fi
done

code=$(status /static/stabbypossum/theme.css)
if [ "${code}" = 301 ]; then
   echo "  ok   /static/stabbypossum/theme.css -> 301"
else
   fail "/static/stabbypossum/theme.css answered ${code}, expected 301"
fi

# Other servers follow these two, and Hubzilla adds a Location without a host
# to the end of the address it asked for: the whole address, or it loops.
public=$(curl -s -m 10 "${base}/.well-known/nodeinfo" |
   grep -o '"href": *"[^"]*/nodeinfo_2_0"' | sed 's/.*"\(http[^"]*\)\/nodeinfo_2_0"/\1/' || true)
[ -n "${public}" ] || fail "/.well-known/nodeinfo names no public address"
while read -r path target; do
   location=$(curl -s -o /dev/null -m 10 -D - "${base}${path}" |
      tr -d '\r' | sed -n 's/^[Ll]ocation: //p' || true)
   if [ "${location}" = "${public}${target}" ]; then
      echo "  ok   ${path} -> ${location}"
   else
      fail "${path} moved to '${location}', expected '${public}${target}'"
   fi
done <<'EOF'
/static/stabbypossum/feed-icon.png /static/dasyure/feed-icon.png
/users/someone /someone
EOF

# Versioned assets are cached for a year, so every one the landing page links
# must carry this image's build: a marker that outlives a deploy leaves
# returning visitors on the old stylesheet.
build=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "${image}" |
   sed -n 's/^DASYURE_BUILD=//p')
landing=$(curl -s -m 10 "${base}/" || true)
markers=$(grep -o '?v=[^"]*' <<<"${landing}" | sort -u || true)
if ! grep -q 'ui\.css?v=' <<<"${landing}"; then
   fail "/ does not link a versioned ui.css"
elif [ -n "${build}" ] && [ "${markers}" = "?v=${build}" ]; then
   echo "  ok   / links its assets with build ${build}"
else
   fail "/ links assets with '$(tr '\n' ' ' <<<"${markers}")', expected only '?v=${build}'"
fi

if [ "${failed}" -ne 0 ]; then
   echo "smoke: ${failed} failure(s), not publishing this image" >&2
   exit 1
fi

echo "smoke: ${image} passed"
