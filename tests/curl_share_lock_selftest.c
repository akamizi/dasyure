/* What libcurl did in production on 2026-10-01: one thread holding the
 * connection pool's lock asks for the SSL session cache's.  With one
 * mutex for both it waited on itself, and every thread that touched
 * libcurl after it waited too.  The pool is no longer shared, but the
 * share still has two kinds of lock (its own and the sessions'), and
 * one may be taken inside the other: each must be its own mutex.  The
 * alarm turns a hang into a failure.
 *
 *   gcc -I src/native-boundaries -o bin/curl_share_lock_selftest \
 *       tests/curl_share_lock_selftest.c -lcurl -lpthread
 */
#include <unistd.h>
#include "curl_bridge.c"

int main(void) {
    pthread_once(&once, initialize);
    alarm(3);
    lock_share(NULL, CURL_LOCK_DATA_CONNECT, CURL_LOCK_ACCESS_SINGLE, NULL);
    lock_share(NULL, CURL_LOCK_DATA_SSL_SESSION, CURL_LOCK_ACCESS_SINGLE, NULL);
    unlock_share(NULL, CURL_LOCK_DATA_SSL_SESSION, NULL);
    unlock_share(NULL, CURL_LOCK_DATA_CONNECT, NULL);
    lock_share(NULL, CURL_LOCK_DATA_SHARE, CURL_LOCK_ACCESS_SINGLE, NULL);
    lock_share(NULL, CURL_LOCK_DATA_SSL_SESSION, CURL_LOCK_ACCESS_SINGLE, NULL);
    unlock_share(NULL, CURL_LOCK_DATA_SSL_SESSION, NULL);
    unlock_share(NULL, CURL_LOCK_DATA_SHARE, NULL);
    puts("curl share locks: ok");
    return 0;
}
