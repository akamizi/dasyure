# Native HTTP and JSON boundaries — refactoring branch, not deployed

## Current checkpoint — 13 September 2026

The older iteration notes below are historical. The authoritative plan is
`doc/native-boundaries-refactoring.md`.

- The complete application builds and links without AWS/GNATCOLL, both with
  the independent cutover project and ordinary Alire release build (80.52 s).
  The manifest and lockfile no longer depend on either library.
- Runtime adapters now use Jansson, libmicrohttpd and libcurl through shared
  helpers. The server binds the configured address, including 0.0.0.0, with
  16 Ada workers; UI login/navigation, C2S edits/deletes, media and signed
  inbox tests have passed. Full smoke and four-instance federation remain.
- Client VJM integration: 400 requests including bounded streaming, early
  close and first-item UTF-8 RSS parsing pass in 0.550 s. Repeated under
  Valgrind: 400 assertions pass in 4.903 s; clean SIGTERM exit, no memory
  errors or definite/indirect leaks reported. This is not TLS/IPv6 coverage.
- Native_GZip replaces AWS's ZLib binding; binary 65,536-byte and empty
  gzip streams pass integrity and byte-for-byte round-trip checks.

## Historical iteration notes (not current implementation status)

- JSON facade callers: 55 application bodies and 20 tests semantically checked.
  Envelope v1/v2 regression executables build without AWS/GNATCOLL and pass.
- `envelope_regression.gpr`: both existing v2 envelope tests plus the shared
  canonical Base64 helper test. It covers 65,536 binary pairs and padding errors.
  Base64 and byte/string conversion GNATprove: 140 checks proved, six deliberate
  raises reported. All byte conversion checks proved. Not exception-free decoding.
- No AWS.Translator use remains in src. RSA retains permissive wire decoding
  through Decode_Compatible, which normalizes into the single canonical decoder.
  `application_tests.gpr` builds/links the RSA verification test without AWS/GNATCOLL and passes under
  Valgrind, including malformed encoding and compatible signature variants.
- `http_fields.gpr`: owned transport-neutral headers, preserved duplicate
  lines/order, case-insensitive lookup, CR/LF rejection and bounded admission.
  The pure header arithmetic/validation helpers have all reported checks proved.
- AWS's temporary request adapter and the MHD prototype now delegate to the
  same `Stabbypossum_HTTP_Request_Gate` and existing SPARK classifier.
- MHD request/response objects now use the shared Stabbypossum_HTTP_Request and
  Stabbypossum_HTTP_Response helpers. Unit tests cover ownership, raw path/query,
  binary NUL bodies, separate cookies and redirects; all pass.
- MHD prototype supports bounded body collection, exact raw target including
  query/escaping, binary NUL bytes, Ada dispatch, response status/headers/body,
  explicit response ownership, 413 overflow and contained handler exceptions.
  It binds only loopback/ephemeral port, and serially dispatches on the polling
  Ada task. It is NOT connected to the UI/API or production lifecycle.
- VJM scenario `tests/native_http_boundary.jmx`: 8 clients, 5 iterations,
  7 cases = 280 requests. All assertions pass; observed statuses are
  200x200, 413x40, 500x40, where the latter two are intentional negative tests.
  Therefore Vegeta's generic success ratio is not this scenario's verdict.
  The final JTL was checked for expected status, count and no assertion failures.
  The run under Valgrind exits zero without definite/indirect leaks or memory
  errors. This does not cover malformed/disconnected clients yet.

Reproduce the HTTP fixture with `server.gpr`, run `bin/server_fixture 30`,
put its printed port in a properties file as `port=NUMBER`, then use:

```sh
vjm -t tests/native_http_boundary.jmx -p fixture.properties -w 8 -d 5s -l result.bin
```

Pending server integration: pre-body authentication/admission, multipart/form
parsing, streaming/file responses, configured bind/lifecycle and all UI/API
callers. Existing production limits must replace prototype ceilings.
No full smoke, four-instance federation gate, commit or push is claimed here.

First vertical slice: an Ada-owned bounded JSON parse/serialize transaction
using Jansson. The application JSON boundary now uses this adapter on the
refactoring branch; it is not deployed.
This is not yet the full field-access/mutation replacement for GNATCOLL.JSON.
libcurl now has an isolated bounded client; libmicrohttpd has an isolated
resource-owning lifecycle prototype. Neither HTTP adapter replaces runtime code yet.

Build (distribution `libjansson-dev` headers, runtime `libjansson4`):

```sh
gprbuild -P src/native-boundaries/wrappers.gpr -p -j4
env -u LD_PRELOAD bin/json_selftest
gnatprove -P src/native-boundaries/limits_proof.gpr --level=2 --report=all
```

For this workstation, sudo is unavailable and only the runtime was installed.
The apt dev package was downloaded and extracted, not installed system-wide.
Build used `-XJANSSON_INCLUDE=/tmp/xeno-jansson-packages/extracted/usr/include`.
The prototype is independent of Alire, AWS, GNATCOLL and generated app config.

## Contracts and deliberate limitations

- Maximum input 1 MiB; preflight nesting 64; per-call allocation budget at most
  8 MiB. These are experimental ceilings, not replacement production payload
  classes. Integration must use the existing per-operation policy.
- Pure SPARK preflight limits size/nesting; Jansson validates syntax, UTF-8,
  duplicate keys and full consumption. Root must be object/array. Integers are
  not coerced through double. Output is caller-owned and zeroed on failure.
- Only bytes and closed results cross the public Ada API. No json_t, C handle,
  borrowed reference or error payload escapes. Normalize is not suitable for
  reserializing a body between signature verification/signing and transport.
- One bounded bump arena per operation, thread-local owner; all memory freed
  after parse/serialize. Allocation frees are deferred to arena teardown. The
  budget includes cumulative scratch allocations, so this may reject earlier
  than a reclaiming allocator. Measure before adopting it for the full DOM.
- Jansson allocator hooks are installed once via pthread_once, NOT changed per
  request. This prototype must be the exclusive Jansson user in its process.
  Integration with any other Jansson consumer requires revisiting this design.
  No long-lived document and no borrowed value may survive the arena lifetime.
- SPARK proves the preflight arithmetic, flow and stated postconditions, not
  the C allocator, Jansson internals or correctness of the whole JSON parser.
  C FFI receives trusted size-checked Ada arguments; it is not a public C API.
- Total process concurrency/memory admission and canonical XULF integration
  remain work before production. Standalone tests print PASS only; adapters
  return errors for a future application boundary to log without payloads.

## Verified in this iteration

- Compilation and executable test PASS using local Jansson 2.14 headers.
- Duplicate keys including escaped equivalents, trailing garbage, malformed
  and invalid UTF-8, integer overflow, scalar root, output exhaustion,
  allocation exhaustion, depth/input limits, exact signed-64-bit integer output.
- Eight Ada tasks, 200 successful and 200 failed parses each (3200 total).
  Protected result aggregation makes any task assertion failure fail the test.
- GNATprove level 2: all reported checks proved for JSON_Limits; detailed
  report in obj/native-boundaries-proof/gnatprove/gnatprove.out.
- ldd without host LD_PRELOAD contains Jansson, Ada runtime and system libs,
  no AWS/GNATCOLL. This supplements, not replaces, clean dependency builds.
- No HTTP test was added; the agreed parallel HTTP runner migration is pending.
- No sanitizer run, physical NFS test, full smoke, production cutover or push
  is claimed for this prototype.

## HTTP prototype status

`client.gpr` builds a GET/HEAD/POST client with explicit pinned IPv4 destination,
existing Stabbypossum IP safety policy, TLS certificate/hostname verification,
disabled proxy/netrc/redirects, unchanged path handling, bounded response body
and aggregate response headers, and finite connection/overall timeouts.
All handles and header lists are private and released per request; curl global
initialization is once per process. This bounds our buffers, not every internal
allocation made by curl/TLS. IPv6, signed custom headers, returned response
headers and feed streaming are still required before replacing S2S or feeds.
`Allow_Test_Loopback` is an explicit fixture-only exception, not a production
configuration setting.

`server.gpr` currently tests only libmicrohttpd lifecycle: loopback bind to an
ephemeral port, external polling (no foreign thread entering Ada), a maximum
of 16 connections, a 32 KiB MHD connection pool and a 10-second idle timeout.
The limited controlled Ada owner closes the daemon on scope exit. Start on an
already started instance is rejected; Stop is idempotent. Calls on one instance
must be serialized by its owner. Requests fail closed: routing, raw target and
header capture, body collection, response ownership and application dispatch
are NOT implemented yet. This is not a usable replacement HTTP server.

Verified: both projects compile; client invalid-input/blocked-address tests
pass without HTTP traffic; 100 MHD start/poll/stop cycles pass, plus scope
finalization. GNATprove level 2 proves all reported JSON_Limits and HTTP_Limits
checks. Network/TLS/signature interoperability has NOT been tested here; use
the agreed parallel HTTP runner for those tests rather than a new serial script.

```sh
gprbuild -P src/native-boundaries/client.gpr -p -j4
env -u LD_PRELOAD bin/client_selftest
gprbuild -P src/native-boundaries/server.gpr -p -j4 \
  -XMHD_INCLUDE=/tmp/xeno-mhd-packages/extracted/usr/include \
  -XMHD_LIB=/tmp/xeno-mhd-packages/extracted/usr/lib/x86_64-linux-gnu
env -u LD_PRELOAD \
  LD_LIBRARY_PATH=/tmp/xeno-mhd-packages/extracted/usr/lib/x86_64-linux-gnu \
  bin/server_selftest
```

MHD packages were downloaded/extracted from apt, not installed system-wide.
No AWS or GNATCOLL project is imported by these prototype projects.

## First application integration

`Stabbypossum_JSON` is now the sole application facade. Native_JSON and
Native_JSON_Values are backend units, not alternative application APIs.
Owned immutable values, field/array access, typed defaults, normalization and
Is_Valid_JSON are implemented. Children retain their arena after parent scope.
Bounded value serialization and functional field set/remove and array append
are implemented. Transformations deep-copy into a new bounded arena, preserving
the original on failure and avoiding cross-document pointers or cycles.
This is intentionally NOT GNATCOLL mutable-alias semantics: migrating callers
must explicitly assign transformed values. Constructors and snapshot-pinned
object iteration are available through the facade as well. Migration of old
callers remains: the full application does NOT yet compile.
`Stabbypossum_JSON_Boundary` uses the facade, not the backend. Raw signed bytes must
never be normalized before signature verification.

`boundary.gpr` compiles the actual application boundary without any AWS or
GNATCOLL project. Object/array/scalar classification, malformed/trailing input,
duplicate-key rejection and failure clearing pass. Child lifetime after parent
scope, assignment/finalization, array-child lifetime and typed defaults also
pass. Application/test GPR imports and
amd64/arm64 Docker apt dependencies were updated for Jansson; a complete app
build and the full behavioral gates remain pending.

The boundary adopts the prototype's explicit 1 MiB input, depth 64 and 8 MiB
allocation limits (larger than the 256 KiB AP payload ceiling). These new JSON
resource limits and strict duplicate rejection require full compatibility tests,
including configuration/probe inputs, before release. Output scratch is bounded
and heap-owned with deterministic finalization, not placed on a worker stack.

`Is_Valid_JSON` catches every Ada exception at the application boundary and
returns False on failure. It uses the existing SPARK `JSON_Accepted` decision,
whose postcondition and checks are proved, alongside the input/depth helpers.
The exception-containing adapter itself is tested, not falsely presented as
proved C code. Validation accepts scalars, rejects duplicate keys/trailing data,
and rejects resource-limit overflow. Tests include every two-byte input starting
with `{` (only `{}` is valid), excessive depth/size, and owned-child lifetime.
All these focused tests and the pure-helper GNATprove run pass.

Serialization uses a separate temporary arena, so repeated writes cannot exhaust
or modify the immutable source document. Output failure clears the buffer and
returns a zero byte count, including non-1-based and empty output buffers.
Transformations enforce the combined depth (64) and serialized size (1 MiB),
not just limits on each separate source value. Focused tests pass for ownership,
failed allocation preserving the original, invalid UTF-8 keys, wrong target
types, combined depth overflow, int64 maximum, embedded NUL strings, repeated
serialization, and 800 transformations/readbacks across 8 concurrent Ada tasks.
These C adapter behaviors are tested, not SPARK-proved.

Constructors cover strings (explicit UTF-8 byte length, including embedded NUL),
signed int64, real, Boolean, null, object and array. Primitive/empty-container
constructors use a 1 KiB arena rather than the full default document budget.
Iterator callbacks can replace the caller's handle or retain a child; the
snapshot remains pinned throughout traversal. Callback exceptions propagate
with controlled cleanup. These cases, invalid UTF-8, constructor OOM and int64
extremes pass in the same focused fixture.

`Stabbypossum_ActivityPub_Boundary.Marshal_Object` now consumes the facade value,
not GNATCOLL.JSON. It calls the canonical JSON boundary to serialize an owned
object with bounded heap output and clear failure, without serialize/reparse.
The focused project compiles this real ActivityPub boundary and its existing
SPARK helper dependencies without AWS/GNATCOLL. Non-object rejection and valid
object marshaling pass. This does NOT yet convert upstream ActivityPub callers;
the signed-input `Marshal_Payload` path is unchanged.

Valgrind on `boundary_selftest`: exit 0, 0 errors, 0 definitely/indirectly/
possibly lost bytes; 3,552 bytes still reachable. Report:
`/tmp/stabbypossum-native-json-values-valgrind.log`. This verifies this fixture,
not production leak-freedom. The prototype reserves the full arena budget per
document/transaction (25 GB cumulative allocation across this stress fixture,
not simultaneous RAM). Allocation churn and migration scalability still need
measurement/optimization before claiming a lightweight production replacement.

## Configuration and disabled-email integration

`Stabbypossum_Server_Config` (including HTTP_Headers and the writable public-profile
overlay) and `Stabbypossum_Email_Delivery` now consume only Stabbypossum_JSON values.
The duplicate private email field reader was removed. Saving the overlay uses
the canonical bounded object serializer; output is compact JSON, with the same
field values and filesystem mutation helper/lock as before.

The email and native config tests build in `application_tests.gpr`, with
no AWS, GNATCOLL, utilada or keystore project in their closure. The existing disabled-email test passes (no SMTP URL,
whitespace URL and explicit disable all skip without filesystem creation).
The new native config test passes on tmpfs: defaults, custom HTTP headers,
UTF-8, escaped quotes/newline overlay roundtrip and duplicate-key rejection.
The rejection case intentionally emits one config error in the fixture.

```sh
alr -n exec -- gprbuild -P application_tests.gpr -p \
  stabbypossum_email_delivery_selftest.adb stabbypossum_native_config_selftest.adb
env -u LD_PRELOAD bin/stabbypossum_email_delivery_selftest
# Create an isolated tmpfs directory first; pass its exact path as argument.
env -u LD_PRELOAD -u STABBYPOSSUM_CONFIG \
  bin/stabbypossum_native_config_selftest /dev/shm/stabbypossum-native-config.PONfJy
```

These are non-HTTP unit/integration tests. SMTP sending is not exercised.
Callers still supplying GNATCOLL values (queue, HTTP header iteration, etc.)
remain to be converted; this is not a claim of a complete application build.

## Feed parser and whole-application compile gate

WordPress parsing now uses facade values/array access and has no GNATCOLL JSON
dependency. `feeds.gpr` imports only the native JSON project and XMLAda SAX
(XML parsing remains required, unlike AWS). Its non-network fixture passes:
WordPress extraction/HTML stripping, invalid root, empty feed, duplicate keys,
trailing garbage, depth/size limits, ordinary RSS and rejection of external
entities. XMLAda was reused from the existing Alire build cache; no download.

`application_cutover.gpr` compiles the REAL main and application sources into a
fresh separate object directory without generated Alire config or old library
project imports. First `gprbuild -p -c -j4` attempt FAILS, as expected during
conversion: missing `aws.ads` / `gnatcoll.ads` exposed in main, durable spool,
envelopes, emoji, storage, queue, HTTP and S2S interfaces. This is a diagnostic
compile gate, not the final release/link project; it must eventually compile,
and production linking/build checks still remain mandatory.

Set GPR_PROJECT_PATH to the cached XMLAda `sax` and `input_sources` project
directories, and JANSSON_INCLUDE to the extracted distribution header directory.
No AWS/GNATCOLL project directories belong in that search path.
