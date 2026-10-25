/* External polling: no MHD thread enters Ada. All body buffers and responses
 * have one owner. TCP and Unix listeners use the same request boundary. */
#define _POSIX_C_SOURCE 200809L
#include <microhttpd.h>
#include <netinet/in.h>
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
                                    const char *);
struct server {
    struct MHD_Daemon *daemon;
    dispatch_fn dispatch;
    admission_fn admit;
    void *context;
    size_t max_body, max_target;
    int listener;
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
struct request {
    char *target;
    char *body;
    size_t used, capacity;
    int initialized, replied, oversized;
};

static enum MHD_Result empty_response(struct MHD_Connection *connection,
                                      unsigned int status) {
    struct MHD_Response *response =
        MHD_create_response_from_buffer(0, (void *)"", MHD_RESPMEM_PERSISTENT);
    if (!response) return MHD_NO;
    enum MHD_Result result = MHD_queue_response(connection, status, response);
    MHD_destroy_response(response);
    return result;
}
/* libmicrohttpd's own messages, a malformed Cookie header for instance,
 * as an XULF line like every other: the default logger printed them
 * bare to stderr.  One write(2) per line, so it does not interleave with
 * the lines Ada writes there. */
static void library_message(void *cls, const char *format, va_list ap) {
    (void)cls;
    char text[512], escaped[1100], line[1500];
    if (vsnprintf(text, sizeof text, format, ap) < 0) return;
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
        "\"context\":\"http.mhd\",\"info\":\"library-message\","
        "\"reason\":\"libmicrohttpd\","
        "\"path\":\"src/native-boundaries/mhd_bridge.c\",\"line\": 1,"
        "\"site\":\"xulf-8f11b468-9a2f-4b60-af40-c942d2ef8a43\","
        "\"message\":\"%s\",\"retry\":\"false\"}\n",
        utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday, utc.tm_hour,
        utc.tm_min, utc.tm_sec, (int)(now.tv_nsec / 10000000), escaped);
    if (length > 0)
        (void)!write(2, line, (size_t)length < sizeof line ? (size_t)length : sizeof line - 1);
}

static void *capture_target(void *cls, const char *uri,
                            struct MHD_Connection *connection) {
    (void)connection;
    struct server *server = cls;
    size_t size = strlen(uri);
    if (size > server->max_target) return NULL;
    struct request *request = calloc(1, sizeof *request);
    if (!request) return NULL;
    request->target = malloc(size + 1);
    if (!request->target) { free(request); return NULL; }
    memcpy(request->target, uri, size + 1);
    return request;
}
static void completed(void *cls, struct MHD_Connection *connection,
                      void **context, enum MHD_RequestTerminationCode reason) {
    (void)cls; (void)connection; (void)reason;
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
    if (!request) return MHD_NO;
    if (!request->initialized) {
        request->initialized = 1;
        unsigned int status = server->admit
            ? server->admit(server->context, connection, method, request->target, version)
            : 0;
        if (status) {
            request->replied = 1;
            return empty_response(connection, status);
        }
        return MHD_YES;
    }
    if (request->replied) return MHD_YES;
    if (*upload_size) {
        if (request->oversized || *upload_size > server->max_body - request->used) {
            request->oversized = 1;
            *upload_size = 0;
            return MHD_YES;
        }
        size_t needed = request->used + *upload_size;
        if (needed > request->capacity) {
            size_t capacity = request->capacity ? request->capacity : 4096;
            if (capacity > server->max_body) capacity = server->max_body;
            while (capacity < needed) {
                capacity = capacity > server->max_body / 2
                    ? server->max_body : capacity * 2;
            }
            char *body = realloc(request->body, capacity);
            if (!body) return MHD_NO;
            request->body = body;
            request->capacity = capacity;
        }
        memcpy(request->body + request->used, upload, *upload_size);
        request->used = needed;
        *upload_size = 0;
        return MHD_YES;
    }
    request->replied = 1;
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
void *xeno_mhd_response(const char *body, size_t size) {
    return MHD_create_response_from_buffer(size, (void *)body, MHD_RESPMEM_MUST_COPY);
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
    return MHD_queue_response(connection, status, response) == MHD_YES;
}
void xeno_mhd_response_free(void *response) {
    if (response) MHD_destroy_response(response);
}
int xeno_mhd_error(void *connection, unsigned int status) {
    return empty_response(connection, status) == MHD_YES;
}
void *xeno_mhd_start(unsigned short *port, dispatch_fn dispatch, admission_fn admit, void *context,
                     size_t max_body, size_t max_target, const char *host,
                     unsigned short requested_port, int shared_listener,
                     unsigned int connections) {
    *port = 0;
    if (!max_body || !max_target || !connections) return NULL;
    struct server *server = calloc(1, sizeof *server);
    if (!server) return NULL;
    server->dispatch = dispatch;
    server->admit = admit;
    server->context = context;
    server->max_body = max_body;
    server->max_target = max_target;
    server->connections = connections;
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
    int socket_flags = fcntl(server->listener, F_GETFL);
    if (socket_flags < 0 || fcntl(server->listener, F_SETFL, socket_flags | O_NONBLOCK)) {
        close(server->listener); MHD_stop_daemon(server->daemon); free_server(server); return NULL;
    }
    return server;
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
            struct pollfd descriptor = { server->listener, POLLIN, 0 };
            if (poll(&descriptor, 1, wait_ms) < 0 && errno != EINTR) return 0;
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
    return MHD_run_wait(server->daemon, wait_ms) == MHD_YES;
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
