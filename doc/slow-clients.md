# Slow clients

The HTTP server runs 16 workers, and each serves one connection at a time.
A client that sends its request a few bytes at a time keeps its worker the
whole while, so sixteen such clients used to stop the server. The rules
below follow Apache's `mod_reqtimeout` and `MaxKeepAliveRequests`.

| Waiting for | Limit | Verdict |
|---|---|---|
| the first request on a new connection | 1 s from the accept | `request_late` |
| the next request on a kept-alive connection | 5 s from the previous answer | `idle_too_long` |
| the rest of the headers | 5 s from the request line | `headers_late` |
| the first byte of a body | 2 s from the end of the headers | `body_late` |
| the rest of the body | 2 s, plus 1 s for every 500 bytes received | `body_too_slow` |

The listening socket also has `TCP_DEFER_ACCEPT` set to 1 s. The kernel
hands over a connection only once data has arrived on it, so a connection
that is opened and then stays silent waits in the kernel, not in a worker.

A connection that breaks a rule is shut down without an answer. The log
gets a warning `slow-client-dropped` with the peer, the phase, the
milliseconds spent in it and the body bytes received. `idle_too_long` is
logged at debug instead. It is how a pooled keep-alive connection expires
(the reverse proxy keeps a pool of them), not a slow client.

While the answer is being written, none of these rules apply. A reader that
does not take the answer is closed by libmicrohttpd's idle timeout of 10 s.

The hundredth answer on one connection carries `Connection: close`, and the
client then queues again with the others. A client that never pauses
between requests can therefore hold a worker for at most 100 requests.

The verdict is the SPARK function `Stabbypossum_Slow_Client_Helpers.Judge`.
Its postcondition is the table above. The bridge in `mhd_bridge.c` measures
the phases, and the Ada side decides and logs.

Behind traefik, which terminates TLS, the headers arrive from the proxy in
one piece. The body is passed on as the client sends it, so the body rules
apply to the real client.
