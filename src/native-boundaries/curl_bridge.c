#include <curl/curl.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

/* The longest a connection may take to open, whatever the transfer's own
   deadline: a remote that does not answer is given up on, not waited for. */
#define CONNECT_TIMEOUT_MS 10000
/* Once the connection is open and the request sent, the longest the first
   byte of the answer may take; after it, the transfer's own deadline. */
#define FIRST_BYTE_TIMEOUT_US 5000000
/* The longest a whole request may take when its caller names no limit. */
#define DEFAULT_TOTAL_MS 20000
/* Slower than this for as long, a transfer is given up on: about 1 KB in
   10 s, a remote that trickles rather than one that is merely far. */
#define LOW_SPEED_BYTES 102L
#define LOW_SPEED_SECONDS 10L

static pthread_once_t once = PTHREAD_ONCE_INIT;
static CURLcode initialized;
/* One share object for the whole process: SSL sessions shared keep the TLS
 * handshake short.  It does not keep the CA store: libcurl caches that in
 * the multi handle, and every request here has its own. */
static CURLSH *share;
/* The CA bundle, read and parsed once for the process; every TLS context
 * takes it (OpenSSL counts the references), where every request read and
 * parsed the whole bundle again.  NULL when it cannot be read: libcurl
 * then reads it per request, as before. */
#define CA_BUNDLE "/etc/ssl/certs/ca-certificates.crt"
static X509_STORE *ca_store;
/* 0 before the first request, 1 loaded, 2 could not be loaded. */
static int ca_store_state;
int xeno_http_ca_store_state(void) { return ca_store_state; }
static CURLcode use_ca_store(CURL *curl, void *ssl_ctx, void *opaque) {
    (void)curl; (void)opaque;
    SSL_CTX_set1_cert_store((SSL_CTX *)ssl_ctx, ca_store);
    return CURLE_OK;
}
/* One mutex per kind of shared data, as libcurl expects.  On 2026-10-01
 * one mutex served every kind while the connection pool was shared too:
 * libcurl held the pool's lock and, inside it, asked for the SSL session
 * cache's -- a TLS 1.3 session ticket read while a pooled connection was
 * handled -- and that thread waited on itself.  Every thread that touched
 * libcurl after it, the HTTP workers included, waited behind it, and the
 * instance stopped answering while the health check said healthy. */
static pthread_mutex_t share_locks[CURL_LOCK_DATA_LAST];
static pthread_mutex_t *share_lock_for(curl_lock_data data) {
    return &share_locks[(data >= 0 && data < CURL_LOCK_DATA_LAST) ? data : CURL_LOCK_DATA_SHARE];
}
static void lock_share(CURL *handle, curl_lock_data data, curl_lock_access access, void *opaque) {
    (void)handle; (void)access; (void)opaque;
    pthread_mutex_lock(share_lock_for(data));
}
static void unlock_share(CURL *handle, curl_lock_data data, void *opaque) {
    (void)handle; (void)opaque;
    pthread_mutex_unlock(share_lock_for(data));
}
static void initialize(void) {
    initialized = curl_global_init(CURL_GLOBAL_DEFAULT);
    if (initialized != CURLE_OK) return;
    for (int kind = 0; kind < CURL_LOCK_DATA_LAST; kind++)
        pthread_mutex_init(&share_locks[kind], NULL);
    ca_store = X509_STORE_new();
    if (ca_store && X509_STORE_load_locations(ca_store, CA_BUNDLE, NULL) != 1) {
        X509_STORE_free(ca_store);
        ca_store = NULL;
    }
    /* As libcurl sets on the store it builds itself. */
    if (ca_store) X509_STORE_set_flags(ca_store, X509_V_FLAG_PARTIAL_CHAIN);
    ca_store_state = ca_store ? 1 : 2;
    share = curl_share_init();
    /* Only SSL sessions (and with them the parsed CA store) are shared.
     * The connection pool is not: it is the shared data libcurl works on
     * longest under its lock, and the one it held when it asked for a
     * second lock and hung the process.  Each request opens its own
     * connection; the shared sessions keep the TLS handshake short.  A few
     * more sockets are a better price than any lock held across another. */
    if (share && (curl_share_setopt(share, CURLSHOPT_SHARE, CURL_LOCK_DATA_SSL_SESSION) ||
                  curl_share_setopt(share, CURLSHOPT_LOCKFUNC, lock_share) ||
                  curl_share_setopt(share, CURLSHOPT_UNLOCKFUNC, unlock_share))) {
        curl_share_cleanup(share);
        share = NULL;  /* requests still work, each parsing the bundle itself */
    }
}
/* Process-lifetime initialization: no cleanup while another task owns a handle. */
/* A growing body starts this large and doubles up to its limit. */
#define GROW_START 65536
struct output {
    char *bytes; size_t used, capacity, headers; int overflow;
    /* With grow, bytes is malloc'd here and capacity grows up to limit;
       out_of_memory is a failed realloc, not a body over the limit. */
    int grow, out_of_memory; size_t limit;
    char *header_bytes; size_t header_capacity;
    int streaming, paused, headers_done; long status;
    CURL *easy; int answered;
};
static size_t write_body(char *data, size_t size, size_t count, void *opaque) {
    struct output *out = opaque;
    if (size && count > SIZE_MAX / size) { out->overflow = 1; return 0; }
    size_t length = size * count;
    if (length > out->capacity - out->used) {
        if (out->streaming) { out->paused = 1; return CURL_WRITEFUNC_PAUSE; }
        if (!out->grow || length > out->limit - out->used) { out->overflow = 1; return 0; }
        size_t want = out->capacity ? out->capacity : GROW_START;
        while (want < out->limit && want - out->used < length)
            want = want > out->limit / 2 ? out->limit : want * 2;
        if (want > out->limit) want = out->limit;
        char *more = realloc(out->bytes, want);
        if (!more) { out->out_of_memory = 1; return 0; }
        out->bytes = more; out->capacity = want;
    }
    memcpy(out->bytes + out->used, data, length);
    out->used += length;
    out->answered = 1;
    return length;
}
static size_t read_header(char *data, size_t size, size_t count, void *opaque) {
    struct output *out = opaque;
    if (size && count > SIZE_MAX / size) { out->overflow = 1; return 0; }
    size_t length = size * count;
    if (length > out->header_capacity - out->headers) { out->overflow = 1; return 0; }
    memcpy(out->header_bytes + out->headers, data, length);
    out->headers += length;
    out->answered = 1;
    if (length > 5 && memcmp(data, "HTTP/", 5) == 0) {
        const char *space = memchr(data, ' ', length);
        if (space && (size_t)(data + length - space) >= 4)
            out->status = (space[1]-'0')*100 + (space[2]-'0')*10 + space[3]-'0';
    }
    if (length == 2 && data[0] == '\r' && data[1] == '\n' && out->status >= 200)
        out->headers_done = 1;
    return length;
}

/* A server that took the connection and the request, then says nothing,
   is given up on five seconds after the request went out.  The clock runs
   only once the body is sent, so a slow upload is not taken for silence. */
static int watch_first_byte(void *opaque, curl_off_t dltotal, curl_off_t dlnow,
                            curl_off_t ultotal, curl_off_t ulnow) {
    struct output *out = opaque;
    curl_off_t started = 0, now = 0;
    (void)dltotal; (void)dlnow;
    if (out->answered || !out->easy) return 0;
    if (ultotal > 0 && ulnow < ultotal) return 0;
    if (curl_easy_getinfo(out->easy, CURLINFO_PRETRANSFER_TIME_T, &started) != CURLE_OK
        || started == 0)
        return 0;  /* still connecting: the connect timeout rules */
    if (curl_easy_getinfo(out->easy, CURLINFO_TOTAL_TIME_T, &now) != CURLE_OK) return 0;
    return now - started > FIRST_BYTE_TIMEOUT_US;
}

/* For the logs: a timeout may be this one, not the caller's deadline. */
long xeno_http_first_byte_timeout_ms(void) { return FIRST_BYTE_TIMEOUT_US / 1000; }

struct stream {
    CURL *easy;
    CURLM *multi;
    struct curl_slist *addresses, *headers;
    struct output out;
    char body[65536], header[65536];
    CURLcode code;
    int done;
};
static int result_code(CURLcode code, int overflow) {
    if (overflow) return 3;
    if (code == CURLE_OPERATION_TIMEDOUT || code == CURLE_ABORTED_BY_CALLBACK) return 1;
    if (code == CURLE_PEER_FAILED_VERIFICATION || code == CURLE_SSL_CONNECT_ERROR
        || code == CURLE_SSL_CACERT_BADFILE) return 2;
    return code == CURLE_OK ? 0 : 4;
}
void xeno_http_stream_close(void *opaque) {
    struct stream *s = opaque;
    if (!s) return;
    if (s->multi) {
        curl_multi_remove_handle(s->multi, s->easy);
        curl_multi_cleanup(s->multi);
    }
    curl_easy_cleanup(s->easy);
    curl_slist_free_all(s->addresses);
    curl_slist_free_all(s->headers);
    free(s);
}
static void step(struct stream *s) {
    int running = 0, queued = 0;
    if (curl_multi_perform(s->multi, &running) != CURLM_OK) {
        s->done = 1; s->code = CURLE_RECV_ERROR; return;
    }
    CURLMsg *message;
    while ((message = curl_multi_info_read(s->multi, &queued))) {
        if (message->msg == CURLMSG_DONE) {
            s->done = 1; s->code = message->data.result;
        }
    }
}
static int wait_step(struct stream *s) {
    int descriptors;
    if (curl_multi_poll(s->multi, NULL, 0, 100, &descriptors) != CURLM_OK) {
        s->done = 1; s->code = CURLE_RECV_ERROR; return 0;
    }
    step(s);
    return 1;
}
int xeno_http_stream_read(void *opaque, char *bytes, size_t capacity, size_t *last) {
    struct stream *s = opaque;
    *last = 0;
    if (!s || !capacity) return 5;
    if (!s->out.used && s->out.paused) {
        s->out.paused = 0;
        CURLcode resumed = curl_easy_pause(s->easy, CURLPAUSE_CONT);
        if (resumed != CURLE_OK) { s->done = 1; s->code = resumed; }
    }
    while (!s->out.used && !s->done) {
        step(s);
        if (!s->out.used && !s->done && !wait_step(s)) break;
    }
    if (s->out.used) {
        size_t take = s->out.used < capacity ? s->out.used : capacity;
        memcpy(bytes, s->out.bytes, take);
        s->out.used -= take;
        memmove(s->out.bytes, s->out.bytes + take, s->out.used);
        *last = take;
        return 0;
    }
    return result_code(s->code, s->out.overflow);
}

int xeno_http_request(const char *host, const char *target, const char *ip,
                      const char *content_type, const char *header_block,
                      int port, int tls, int verb,
                      int timeout, const char *body, size_t body_length,
                      char *output, size_t capacity, size_t *last, int *http,
                      char *header_output, size_t header_capacity, size_t *header_last, void **stream_result,
                      char **grown, size_t *grown_capacity) {
    /* With grown, output is unused and capacity is the body's limit: the
       body goes to a buffer malloc'd as it comes, handed back in *grown
       on success (the caller frees it with xeno_http_free), freed here
       otherwise.  A stream never uses it. */
    *last = 0; *http = 0; *header_last = 0;
    if (grown) { *grown = NULL; *grown_capacity = 0; }
    if (stream_result) *stream_result = NULL;
    if (pthread_once(&once, initialize) || initialized != CURLE_OK) return 5;
    CURL *curl = curl_easy_init();
    if (!curl) return 5;
    char url[8500], resolve[320], type[160];
    struct curl_slist *addresses = NULL, *headers = NULL;
    struct stream *s = stream_result ? calloc(1, sizeof *s) : NULL;
    if (stream_result && !s) { curl_easy_cleanup(curl); return 5; }
    struct output local = {.bytes=grown ? NULL : output, .capacity=grown ? 0 : capacity,
                           .grow=grown != NULL, .limit=capacity,
                           .header_bytes=header_output, .header_capacity=header_capacity};
    struct output *out = s ? &s->out : &local;
    if (s) {
        s->easy = curl;
        out->bytes = s->body; out->capacity = sizeof s->body;
        out->header_bytes = s->header; out->header_capacity = sizeof s->header;
        out->streaming = 1;
    }
    CURLcode code = CURLE_FAILED_INIT;
    long status = 0;
    if (snprintf(url, sizeof url, "%s://%s:%d%s", tls ? "https" : "http",
                 host, port, target) >= (int)sizeof url) goto done;
    if (snprintf(resolve, sizeof resolve, "%s:%d:%s", host, port, ip)
        >= (int)sizeof resolve) goto done;
    if (snprintf(type, sizeof type, "Content-Type: %s", content_type)
        >= (int)sizeof type) goto done;
    addresses = curl_slist_append(NULL, resolve);
    if (*content_type) headers = curl_slist_append(NULL, type);
    if (!addresses || (*content_type && !headers)) goto done;
    /* The Ada header helper validates names/values. Only its separators are
     * interpreted here; libcurl owns its copied list until cleanup. */
    const char *line = header_block;
    while (*line) {
        const char *end = strchr(line, '\n');
        if (!end || end == line) goto done;
        size_t length = (size_t)(end - line);
        char *copy = malloc(length + 1);
        if (!copy) goto done;
        memcpy(copy, line, length);
        copy[length] = 0;
        struct curl_slist *next = curl_slist_append(headers, copy);
        free(copy);
        if (!next) goto done;
        headers = next;
        line = end + 1;
    }
#define SET(option, value) do { code = curl_easy_setopt(curl, option, value); \
    if (code != CURLE_OK) goto done; } while (0)
    SET(CURLOPT_URL, url);
    SET(CURLOPT_RESOLVE, addresses);
    SET(CURLOPT_PROXY, "");
    SET(CURLOPT_NOPROXY, "*");
    SET(CURLOPT_NETRC, (long)CURL_NETRC_IGNORED);
    SET(CURLOPT_PROTOCOLS_STR, "http,https");
    SET(CURLOPT_FOLLOWLOCATION, 0L);
    SET(CURLOPT_PATH_AS_IS, 1L);
    SET(CURLOPT_NOSIGNAL, 1L);
    /* A host that never answers costs ten seconds at most: with no
       deadline given, connecting waited on the kernel's own retries, two
       minutes and more, and held the folder's one thread that long. */
    SET(CURLOPT_CONNECTTIMEOUT_MS,
        (long)(timeout > 0 && timeout < CONNECT_TIMEOUT_MS ? timeout : CONNECT_TIMEOUT_MS));
    SET(CURLOPT_TIMEOUT_MS, (long)(timeout > 0 ? timeout : DEFAULT_TOTAL_MS));
    /* Not on a stream: its reader pauses the transfer while it parses. */
    if (!s) {
        SET(CURLOPT_LOW_SPEED_LIMIT, LOW_SPEED_BYTES);
        SET(CURLOPT_LOW_SPEED_TIME, LOW_SPEED_SECONDS);
    }
    SET(CURLOPT_SSL_VERIFYPEER, 1L);
    SET(CURLOPT_SSL_VERIFYHOST, 2L);
    if (ca_store) {
        /* No file for libcurl to read: the context gets the parsed store. */
        SET(CURLOPT_CAINFO, NULL);
        SET(CURLOPT_CAPATH, NULL);
        SET(CURLOPT_SSL_CTX_FUNCTION, use_ca_store);
    }
    if (share) SET(CURLOPT_SHARE, share);
    SET(CURLOPT_HTTPHEADER, headers);
    SET(CURLOPT_WRITEFUNCTION, write_body);
    SET(CURLOPT_WRITEDATA, out);
    SET(CURLOPT_HEADERFUNCTION, read_header);
    SET(CURLOPT_HEADERDATA, out);
    out->easy = curl;
    SET(CURLOPT_XFERINFOFUNCTION, watch_first_byte);
    SET(CURLOPT_XFERINFODATA, out);
    SET(CURLOPT_NOPROGRESS, 0L);
    if (verb == 1) SET(CURLOPT_NOBODY, 1L);
    else if (verb == 2) {
        SET(CURLOPT_POST, 1L);
        SET(CURLOPT_POSTFIELDS, body);
        SET(CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)body_length);
    }
    if (s) {
        s->addresses = addresses; s->headers = headers;
        s->multi = curl_multi_init();
        if (!s->multi || curl_multi_add_handle(s->multi, curl) != CURLM_OK) {
            xeno_http_stream_close(s); return 5;
        }
        step(s);
        while (!out->headers_done && !s->done)
            if (!wait_step(s)) break;
        if (!out->headers_done || (s->done && s->code != CURLE_OK) ||
            out->headers > header_capacity) {
            int result = result_code(s->code, out->overflow);
            xeno_http_stream_close(s);
            return result ? result : 4;
        }
        memcpy(header_output, out->header_bytes, out->headers);
        *http = (int)out->status; *header_last = out->headers;
        *stream_result = s;
        return 0;
    }
    code = curl_easy_perform(curl);
    if (code == CURLE_OK) code = curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
done:
    if (s) free(s);
    curl_easy_cleanup(curl);
    curl_slist_free_all(addresses);
    curl_slist_free_all(headers);
    int result = local.out_of_memory ? 5 : result_code(code, local.overflow);
    if (result) { if (grown) free(local.bytes); return result; }
    *last = local.used; *http = (int)status; *header_last = local.headers;
    if (grown) { *grown = local.bytes; *grown_capacity = local.capacity; }
    return 0;
}
void xeno_http_free(char *bytes) { free(bytes); }
