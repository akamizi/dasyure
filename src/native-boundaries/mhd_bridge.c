/* External polling: no MHD thread enters Ada. All body buffers and responses
 * have one owner. TCP and Unix listeners use the same request boundary. */
#define _POSIX_C_SOURCE 200809L
#include <microhttpd.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <netdb.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <stdio.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdarg.h>
#include <time.h>

typedef int (*dispatch_fn)(void *, void *, const char *, const char *,
                          const char *, const char *, size_t);
typedef unsigned int (*admission_fn)(void *, void *, const char *, const char *,
                                    const char *, size_t *);
/* Ada's verdict on a connection: phase, milliseconds in it, body bytes
 * received, peer; 0 keeps it. */
typedef unsigned int (*judge_fn)(void *, int, long long, unsigned long long,
                                 const char *);

/* What a connection is waiting for, in the order of Ada's
 * Dasyure_Slow_Client_Helpers.Phase. */
enum phase { NO_CONNECTION, FIRST_REQUEST, NEXT_REQUEST, READING_HEADERS,
             AWAITING_BODY, READING_BODY, ANSWERING };
/* After this many requests a connection is answered with Connection: close
 * and the client queues again with the others: one that never pauses
 * would otherwise keep its worker for ever. */
#define MAX_REQUESTS_PER_CONNECTION 100u

struct watch {
    struct MHD_Connection *connection;
    struct watch *next, *previous;
    enum phase phase;
    struct timespec since;
    unsigned long long received;
    unsigned int requests;
    int dropped;
    int target_too_long;
    char peer[INET6_ADDRSTRLEN];
};
#define IDLE_WAIT_MS 1000
struct server {
    struct MHD_Daemon *daemon;
    dispatch_fn dispatch;
    admission_fn admit;
    judge_fn judge;
    struct watch *watched;
    void *context;
    size_t max_body, max_target;
    int listener;
    /* Read end of the service's wake pipe, or -1: with no connection the
     * task waits on the listener and on this, not in short turns. */
    int wake;
    unsigned int connections;
    char unix_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
    dev_t unix_device;
    ino_t unix_inode;
};
static void free_server(struct server *server) {
    if (server->unix_path[0]) {
        struct stat st;
        /* Never remove a pre-existing/replaced path belonging to somebody else. */
        if (!lstat(server->unix_path, &st) && S_ISSOCK(st.st_mode)
            && st.st_dev == server->unix_device && st.st_ino == server->unix_inode)
            (void)unlink(server->unix_path);
    }
    free(server);
}
static void bridge_warn(const char *info, const char *reason, const char *site,
                        const char *text);
static struct timespec monotonic_now(void) {
    struct timespec now = { 0, 0 };
    (void)clock_gettime(CLOCK_MONOTONIC, &now);
    return now;
}
static struct watch *watch_of(struct MHD_Connection *connection) {
    const union MHD_ConnectionInfo *info =
        MHD_get_connection_info(connection, MHD_CONNECTION_INFO_SOCKET_CONTEXT);
    return info ? info->socket_context : NULL;
}
static void enter(struct watch *watch, enum phase phase) {
    if (!watch) return;
    watch->phase = phase;
    watch->since = monotonic_now();
}
static void track(void *cls, struct MHD_Connection *connection,
                  void **socket_context, enum MHD_ConnectionNotificationCode code) {
    struct server *server = cls;
    if (code == MHD_CONNECTION_NOTIFY_STARTED) {
        struct watch *watch = calloc(1, sizeof *watch);
        /* Without one the connection is served unwatched, as before. */
        if (!watch) {
            bridge_warn("connection-unwatched", "out-of-memory",
                        "xulf-5e2a7c41-9b3d-4f86-a0e5-1c7d8b2f6a93", "");
            return;
        }
        watch->connection = connection;
        const union MHD_ConnectionInfo *info =
            MHD_get_connection_info(connection, MHD_CONNECTION_INFO_CLIENT_ADDRESS);
        const struct sockaddr *address = info ? info->client_addr : NULL;
        if (address && address->sa_family == AF_INET)
            inet_ntop(AF_INET, &((const struct sockaddr_in *)address)->sin_addr,
                      watch->peer, sizeof watch->peer);
        else if (address && address->sa_family == AF_INET6)
            inet_ntop(AF_INET6, &((const struct sockaddr_in6 *)address)->sin6_addr,
                      watch->peer, sizeof watch->peer);
        else
            strcpy(watch->peer, "local");
        enter(watch, FIRST_REQUEST);
        watch->next = server->watched;
        if (server->watched) server->watched->previous = watch;
        server->watched = watch;
        *socket_context = watch;
    } else if (code == MHD_CONNECTION_NOTIFY_CLOSED) {
        struct watch *watch = *socket_context;
        if (!watch) return;
        if (watch->previous) watch->previous->next = watch->next;
        else server->watched = watch->next;
        if (watch->next) watch->next->previous = watch->previous;
        free(watch);
        *socket_context = NULL;
    }
}
/* The last answer a connection gets says so. */
static void close_if_last(struct MHD_Connection *connection,
                          struct MHD_Response *response) {
    struct watch *watch = watch_of(connection);
    if (watch && watch->requests >= MAX_REQUESTS_PER_CONNECTION)
        (void)MHD_add_response_header(response, MHD_HTTP_HEADER_CONNECTION, "close");
}

struct request {
    char *target;
    char *body;
    size_t used, capacity, limit;
    int initialized, replied, oversized;
};

static enum MHD_Result empty_response(struct MHD_Connection *connection,
                                      unsigned int status) {
    struct MHD_Response *response =
        MHD_create_response_from_buffer(0, (void *)"", MHD_RESPMEM_PERSISTENT);
    if (!response) return MHD_NO;
    close_if_last(connection, response);
    enum MHD_Result result = MHD_queue_response(connection, status, response);
    MHD_destroy_response(response);
    return result;
}
/* libmicrohttpd's own messages, a malformed Cookie header for instance,
 * as an XULF line like every other: the default logger printed them
 * bare to stderr.  One write(2) per line, so it does not interleave with
 * the lines Ada writes there. */
static void bridge_warn(const char *info, const char *reason, const char *site,
                        const char *text) {
    char escaped[1100], line[1500];
    size_t out = 0;
    for (const unsigned char *c = (const unsigned char *)text;
         *c && out + 7 < sizeof escaped; c++) {
        if (*c == '"' || *c == '\\') {
            escaped[out++] = '\\'; escaped[out++] = (char)*c;
        } else if (*c < 0x20) {
            if (*c != '\n') out += (size_t)snprintf(escaped + out, 7, "\\u%04x", *c);
        } else {
            escaped[out++] = (char)*c;
        }
    }
    escaped[out] = 0;
    struct timespec now;
    struct tm utc;
    if (clock_gettime(CLOCK_REALTIME, &now) || !gmtime_r(&now.tv_sec, &utc)) return;
    int length = snprintf(line, sizeof line,
        "{\"format\":\"XULF\",\"version\":1,\"timestamp\":"
        "\"%04d-%02d-%02d %02d:%02d:%02d.%02d\",\"level\":\"warn\","
        "\"context\":\"http.mhd\",\"info\":\"%s\","
        "\"reason\":\"%s\","
        "\"path\":\"src/native-boundaries/mhd_bridge.c\",\"line\": 1,"
        "\"site\":\"%s\","
        "\"message\":\"%s\",\"retry\":\"false\"}\n",
        utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday, utc.tm_hour,
        utc.tm_min, utc.tm_sec, (int)(now.tv_nsec / 10000000), info, reason,
        site, escaped);
    if (length > 0)
        (void)!write(2, line, (size_t)length < sizeof line ? (size_t)length : sizeof line - 1);
}
static void library_message(void *cls, const char *format, va_list ap) {
    (void)cls;
    char text[512];
    if (vsnprintf(text, sizeof text, format, ap) < 0) return;
    bridge_warn("library-message", "libmicrohttpd",
                "xulf-8f11b468-9a2f-4b60-af40-c942d2ef8a43", text);
}

/* A request this bridge cannot take, with the client and the size that
 * decided it: libmicrohttpd only says "internal error" when the
 * connection is closed instead. */
static void refused(struct watch *watch, const char *reason, const char *site,
                    unsigned long long size) {
    char text[128];
    snprintf(text, sizeof text, "peer %s, %llu bytes",
             watch && watch->peer[0] ? watch->peer : "unknown", size);
    bridge_warn("request-refused", reason, site, text);
}
static void *capture_target(void *cls, const char *uri,
                            struct MHD_Connection *connection) {
    struct server *server = cls;
    struct watch *watch = watch_of(connection);
    if (watch) {
        watch->requests++;
        watch->received = 0;
        watch->target_too_long = 0;
        enter(watch, READING_HEADERS);
    }
    size_t size = strlen(uri);
    if (size > server->max_target) {
        /* Answered 414 by receive, which finds no request. */
        if (watch) watch->target_too_long = 1;
        refused(watch, "target-too-long", "xulf-13fa690e-a8e7-4b42-802e-25bcbdf8ad52", size);
        return NULL;
    }
    struct request *request = calloc(1, sizeof *request);
    if (!request) {
        refused(watch, "out-of-memory", "xulf-ba8ea283-e5ed-4f20-88c4-0395f47b9c22", size);
        return NULL;
    }
    request->target = malloc(size + 1);
    if (!request->target) {
        refused(watch, "out-of-memory", "xulf-b587ed74-160c-4a4f-b29f-1b038bce314c", size);
        free(request);
        return NULL;
    }
    memcpy(request->target, uri, size + 1);
    return request;
}
static void completed(void *cls, struct MHD_Connection *connection,
                      void **context, enum MHD_RequestTerminationCode reason) {
    (void)cls; (void)reason;
    struct watch *watch = watch_of(connection);
    if (watch) watch->received = 0;
    enter(watch, NEXT_REQUEST);
    struct request *request = *context;
    if (request) {
        free(request->target);
        free(request->body);
        free(request);
        *context = NULL;
    }
}
static enum MHD_Result receive(void *cls, struct MHD_Connection *connection,
    const char *url, const char *method, const char *version,
    const char *upload, size_t *upload_size, void **context) {
    (void)url;
    struct server *server = cls;
    struct request *request = *context;
    struct watch *watch = watch_of(connection);
    if (!request)
        return empty_response(connection, watch && watch->target_too_long ? 414 : 503);
    if (!request->initialized) {
        request->initialized = 1;
        size_t limit = server->max_body;
        unsigned int status = server->admit
            ? server->admit(server->context, connection, method, request->target,
                            version, &limit)
            : 0;
        if (status) {
            request->replied = 1;
            enter(watch, ANSWERING);
            return empty_response(connection, status);
        }
        if (!limit || limit > server->max_body) limit = server->max_body;
        request->limit = limit;
        const char *length = MHD_lookup_connection_value(connection, MHD_HEADER_KIND,
            MHD_HTTP_HEADER_CONTENT_LENGTH);
        int has_body = (length && strspn(length, "0") != strlen(length))
            || MHD_lookup_connection_value(connection, MHD_HEADER_KIND,
                   MHD_HTTP_HEADER_TRANSFER_ENCODING);
        enter(watch, has_body ? AWAITING_BODY : ANSWERING);
        return MHD_YES;
    }
    if (request->replied) return MHD_YES;
    if (*upload_size) {
        if (watch) {
            /* Awaiting_Body and Reading_Body share the end of the headers. */
            watch->phase = READING_BODY;
            watch->received += *upload_size;
        }
        if (request->oversized || *upload_size > request->limit - request->used) {
            request->oversized = 1;
            *upload_size = 0;
            return MHD_YES;
        }
        size_t needed = request->used + *upload_size;
        if (needed > request->capacity) {
            size_t capacity = request->capacity ? request->capacity : 4096;
            if (capacity > request->limit) capacity = request->limit;
            while (capacity < needed) {
                capacity = capacity > request->limit / 2
                    ? request->limit : capacity * 2;
            }
            char *body = realloc(request->body, capacity);
            if (!body) {
                refused(watch, "body-out-of-memory", "xulf-1a3cb131-8eff-4d5e-b2d6-f93b18f57890", capacity);
                return MHD_NO;
            }
            request->body = body;
            request->capacity = capacity;
        }
        memcpy(request->body + request->used, upload, *upload_size);
        request->used = needed;
        *upload_size = 0;
        return MHD_YES;
    }
    request->replied = 1;
    enter(watch, ANSWERING);
    if (request->oversized) return empty_response(connection, 413);
    if (!server->dispatch) return empty_response(connection, 503);
    return server->dispatch(server->context, connection, method, request->target,
        version, request->body, request->used) ? MHD_YES : MHD_NO;
}
typedef int (*header_fn)(void *, const char *, const char *);
struct header_walk { header_fn visit; void *context; int valid; };
static enum MHD_Result visit_header(void *cls, enum MHD_ValueKind kind,
                                   const char *name, const char *value) {
    (void)kind;
    struct header_walk *walk = cls;
    if (!name || !walk->visit(walk->context, name, value ? value : "")) {
        walk->valid = 0;
        return MHD_NO;
    }
    return MHD_YES;
}
int xeno_mhd_headers(void *connection, header_fn visit, void *context) {
    struct header_walk walk = { visit, context, 1 };
    MHD_get_connection_values(connection, MHD_HEADER_KIND, visit_header, &walk);
    return walk.valid;
}
/* A file answered from disk: libmicrohttpd reads (or sendfiles) it into
 * the socket and closes the descriptor when the response is destroyed, so
 * the body never passes through the process's memory.  The last component
 * is not followed if it is a link, and only a regular file is served.
 * NULL with *missing set when the file is gone (404), clear otherwise. */
void *xeno_mhd_file_response(const char *path, int *missing) {
    *missing = 0;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        *missing = (errno == ENOENT);
        return NULL;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return NULL;
    }
    struct MHD_Response *response =
        MHD_create_response_from_fd64((uint64_t)st.st_size, fd);
    if (!response) close(fd);
    return response;
}
/* A body Ada copies into in slices, then handed to libmicrohttpd, which
 * frees it once sent (or here, when the response cannot be made). */
void *xeno_mhd_body_alloc(size_t size) { return malloc(size ? size : 1); }
void xeno_mhd_body_free(void *body) { free(body); }
void *xeno_mhd_owned_response(void *body, size_t size) {
    if (size == 0) {
        /* Nothing to own: whether libmicrohttpd frees an empty buffer is
         * not something to count on for every 202 and 204. */
        free(body);
        return MHD_create_response_from_buffer(0, (void *)"", MHD_RESPMEM_PERSISTENT);
    }
    struct MHD_Response *response =
        MHD_create_response_from_buffer(size, body, MHD_RESPMEM_MUST_FREE);
    if (!response) free(body);
    return response;
}
void xeno_mhd_copy_bytes(const char *source, void *destination, size_t size) {
    if (size) memcpy(destination, source, size);
}
void xeno_mhd_copy_slice(const char *source, void *destination, size_t offset, size_t size) {
    if (size) memcpy(destination, source + offset, size);
}
typedef int (*part_fn)(void *, const char *, const char *, const char *,
                       const char *, uint64_t, size_t);
struct part_walk { part_fn visit; void *context; };
static enum MHD_Result visit_part(void *cls, enum MHD_ValueKind kind,
    const char *key, const char *filename, const char *content_type,
    const char *encoding, const char *data, uint64_t offset, size_t size) {
    (void)kind;
    struct part_walk *walk = cls;
    /* Do not silently reinterpret encoded file bytes. */
    if (encoding && *encoding && strcmp(encoding, "binary") &&
        strcmp(encoding, "8bit") && strcmp(encoding, "7bit")) return MHD_NO;
    return walk->visit(walk->context, key ? key : "", filename ? filename : "",
        content_type ? content_type : "application/octet-stream", data,
        offset, size) ? MHD_YES : MHD_NO;
}
int xeno_mhd_parse_form(void *connection, const char *body, size_t size,
                        part_fn visit, void *context) {
    struct part_walk walk = { visit, context };
    struct MHD_PostProcessor *parser = MHD_create_post_processor(connection, 16384,
        visit_part, &walk);
    if (!parser) return 0;
    enum MHD_Result parsed = MHD_post_process(parser, body, size);
    enum MHD_Result finished = MHD_destroy_post_processor(parser);
    return parsed == MHD_YES && finished == MHD_YES;
}
int xeno_mhd_response_header(void *response, const char *name, const char *value) {
    /* MHD owns wire framing and derives the exact length from its owned body.
     * Application Content-Length is metadata, not a second framing authority. */
    if (!strcasecmp(name, "Content-Length")) return 1;
    return MHD_add_response_header(response, name, value) == MHD_YES;
}
int xeno_mhd_send(void *connection, void *response, unsigned int status) {
    close_if_last(connection, response);
    return MHD_queue_response(connection, status, response) == MHD_YES;
}
void xeno_mhd_response_free(void *response) {
    if (response) MHD_destroy_response(response);
}
int xeno_mhd_error(void *connection, unsigned int status) {
    return empty_response(connection, status) == MHD_YES;
}
void *xeno_mhd_start(unsigned short *port, dispatch_fn dispatch, admission_fn admit,
                     judge_fn judge, void *context,
                     size_t max_body, size_t max_target, const char *host,
                     unsigned short requested_port, int shared_listener,
                     unsigned int connections) {
    *port = 0;
    if (!max_body || !max_target || !connections) return NULL;
    struct server *server = calloc(1, sizeof *server);
    if (!server) return NULL;
    server->dispatch = dispatch;
    server->admit = admit;
    server->judge = judge;
    server->context = context;
    server->max_body = max_body;
    server->max_target = max_target;
    server->connections = connections;
    server->wake = -1;
    struct addrinfo hints, *addresses = NULL;
    char service[6];
    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV;
    snprintf(service, sizeof service, "%u", (unsigned int)requested_port);
    int unix_socket = host && host[0] == '/';
    if (!host || (!unix_socket && getaddrinfo(host, service, &hints, &addresses))) {
        free(server);
        return NULL;
    }
    unsigned int flags = MHD_USE_ERROR_LOG |
        (addresses && addresses->ai_family == AF_INET6 ? MHD_USE_IPv6 : 0);
    int listener = shared_listener >= 0 ? dup(shared_listener) : -1;
    if (shared_listener >= 0 && listener < 0) {
        if (addresses) freeaddrinfo(addresses);
        free_server(server); return NULL;
    }
    if (unix_socket && shared_listener < 0) {
        struct sockaddr_un address;
        memset(&address, 0, sizeof address);
        address.sun_family = AF_UNIX;
        if (strlen(host) >= sizeof address.sun_path) { free_server(server); return NULL; }
        strcpy(address.sun_path, host);
        listener = socket(AF_UNIX, SOCK_STREAM, 0);
        if (listener < 0) { free_server(server); return NULL; }
        if (bind(listener, (struct sockaddr *)&address, sizeof address)) {
            close(listener); free_server(server); return NULL;
        }
        struct stat st;
        if (lstat(host, &st)) { close(listener); free_server(server); return NULL; }
        strcpy(server->unix_path, host);
        server->unix_device = st.st_dev;
        server->unix_inode = st.st_ino;
        if (listen(listener, SOMAXCONN)) {
            close(listener); free_server(server); return NULL;
        }
    }
    struct MHD_OptionItem bind_options[] = {
        { listener >= 0 ? MHD_OPTION_LISTEN_SOCKET : MHD_OPTION_SOCK_ADDR,
          listener >= 0 ? (intptr_t)listener : 0,
          listener >= 0 ? NULL : (void *)addresses->ai_addr },
        { MHD_OPTION_END, 0, NULL }
    };
    server->daemon = MHD_start_daemon(flags, requested_port, NULL, NULL, receive, server,
        /* First, or the library warns that some messages escape it. */
        MHD_OPTION_EXTERNAL_LOGGER, library_message, NULL,
        MHD_OPTION_ARRAY, bind_options,
        /* This option means REUSEPORT, not the REUSEADDR used for restart. */
        MHD_OPTION_LISTENING_ADDRESS_REUSE, (unsigned int)0,
        MHD_OPTION_CONNECTION_LIMIT, connections,
        MHD_OPTION_CONNECTION_MEMORY_LIMIT, (size_t)32768,
        MHD_OPTION_CONNECTION_TIMEOUT, (unsigned int)10,
        MHD_OPTION_URI_LOG_CALLBACK, capture_target, server,
        MHD_OPTION_NOTIFY_COMPLETED, completed, server,
        MHD_OPTION_NOTIFY_CONNECTION, track, server,
        MHD_OPTION_END);
    if (addresses) freeaddrinfo(addresses);
    if (!server->daemon) {
        if (listener >= 0) close(listener);
        free_server(server); return NULL;
    }
    const union MHD_DaemonInfo *info =
        MHD_get_daemon_info(server->daemon, MHD_DAEMON_INFO_BIND_PORT);
    unsigned short actual_port = info ? info->port : 0;
    if (!actual_port && listener >= 0) {
        struct sockaddr_storage bound;
        socklen_t length = sizeof bound;
        if (!getsockname(listener, (struct sockaddr *)&bound, &length)) {
            if (bound.ss_family == AF_INET)
                actual_port = ntohs(((struct sockaddr_in *)&bound)->sin_port);
            else if (bound.ss_family == AF_INET6)
                actual_port = ntohs(((struct sockaddr_in6 *)&bound)->sin6_port);
        }
    }
    if (!actual_port && !unix_socket) {
        MHD_stop_daemon(server->daemon);
        free_server(server);
        return NULL;
    }
    *port = actual_port;
    server->listener = (int)MHD_quiesce_daemon(server->daemon);
    if (server->listener < 0) {
        MHD_stop_daemon(server->daemon); free_server(server); return NULL;
    }
#ifdef TCP_DEFER_ACCEPT
    /* A connection reaches a worker only once it has sent something: one
     * opened and left silent waits in the kernel, not in a worker. */
    if (!unix_socket) {
        int seconds = 1;
        if (setsockopt(server->listener, IPPROTO_TCP, TCP_DEFER_ACCEPT,
                       &seconds, sizeof seconds))
            bridge_warn("defer-accept-refused", "setsockopt-failed",
                        "xulf-0c5b9e8e-3f0e-4a1f-9a07-6b2d1e7f4c35", strerror(errno));
    }
#endif
    int socket_flags = fcntl(server->listener, F_GETFL);
    if (socket_flags < 0 || fcntl(server->listener, F_SETFL, socket_flags | O_NONBLOCK)) {
        close(server->listener); MHD_stop_daemon(server->daemon); free_server(server); return NULL;
    }
    return server;
}
/* Ada judges every connection after each turn; a dropped one is shut down
 * here, and the library closes it at its next turn. */
static void judge_connections(struct server *server) {
    if (!server->judge) return;
    struct timespec now = monotonic_now();
    for (struct watch *watch = server->watched; watch; watch = watch->next) {
        if (watch->dropped) continue;
        long long elapsed = (long long)(now.tv_sec - watch->since.tv_sec) * 1000
            + (now.tv_nsec - watch->since.tv_nsec) / 1000000;
        if (elapsed < 0) elapsed = 0;
        if (!server->judge(server->context, (int)watch->phase, elapsed,
                           watch->received, watch->peer)) continue;
        const union MHD_ConnectionInfo *info =
            MHD_get_connection_info(watch->connection, MHD_CONNECTION_INFO_CONNECTION_FD);
        if (info) {
            (void)shutdown(info->connect_fd, SHUT_RDWR);
            watch->dropped = 1;
        }
    }
}
int xeno_mhd_poll(void *handle, int wait_ms) {
    struct server *server = handle;
    const union MHD_DaemonInfo *info =
        MHD_get_daemon_info(server->daemon, MHD_DAEMON_INFO_CURRENT_CONNECTIONS);
    if (!info) return 0;
    unsigned int active = info->num_connections;
    if (active < server->connections) {
        /* Do not let MHD accept a burst and close the surplus at its per-daemon
         * limit. Leave queued connections for the other owning Ada tasks. */
        if (!active && wait_ms > 0) {
            /* No connection, so nothing to judge: wait for one, or for the
             * wake that Stop writes, up to a second instead of wait_ms. */
            struct pollfd descriptor[2] = {
                { server->listener, POLLIN, 0 }, { server->wake, POLLIN, 0 } };
            int count = server->wake >= 0 ? 2 : 1;
            int wait = server->wake >= 0 ? IDLE_WAIT_MS : wait_ms;
            if (poll(descriptor, count, wait) < 0 && errno != EINTR) return 0;
            wait_ms = 0;
        }
        struct sockaddr_storage peer;
        socklen_t length = sizeof peer;
        int accepted = accept(server->listener, (struct sockaddr *)&peer, &length);
        if (accepted >= 0) {
            if (MHD_add_connection(server->daemon, accepted,
                (const struct sockaddr *)&peer, length) != MHD_YES) return 0;
            wait_ms = 0;
        } else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) return 0;
    }
    if (MHD_run_wait(server->daemon, wait_ms) != MHD_YES) return 0;
    judge_connections(server);
    return 1;
}
void xeno_mhd_set_wake(void *handle, int wake) {
    struct server *server = handle;
    if (server) server->wake = wake;
}
/* The service's wake pipe: its two ends, non-blocking and closed on exec.
 * Written once by Stop; never drained, since every task that sees it is
 * about to stop. */
int xeno_mhd_wake_open(int *read_end, int *write_end) {
    int fds[2];
    *read_end = *write_end = -1;
    if (pipe(fds) != 0) return 0;
    for (int i = 0; i < 2; i++) {
        int flags = fcntl(fds[i], F_GETFL);
        if (flags < 0 || fcntl(fds[i], F_SETFL, flags | O_NONBLOCK) != 0
            || fcntl(fds[i], F_SETFD, FD_CLOEXEC) != 0) {
            (void)close(fds[0]);
            (void)close(fds[1]);
            return 0;
        }
    }
    *read_end = fds[0];
    *write_end = fds[1];
    return 1;
}
void xeno_mhd_wake_signal(int write_end) {
    char one = 1;
    if (write_end >= 0) (void)!write(write_end, &one, 1);
}
void xeno_mhd_wake_close(int fd) {
    if (fd >= 0) (void)close(fd);
}
/* Duplicates share this listener, but every daemon and every accepted
 * connection is polled by exactly one Ada task. No foreign thread enters Ada. */
int xeno_mhd_listener(void *handle) {
    struct server *server = handle;
    return server->listener;
}
void xeno_mhd_stop(void *handle) {
    struct server *server = handle;
    MHD_stop_daemon(server->daemon);
    close(server->listener);
    free_server(server);
}
