#include <zlib.h>
#include <stdlib.h>
#include <stdint.h>
#include <limits.h>
int xeno_gzip_compress(const void *data, size_t length, void **output, size_t *size) {
    *output = NULL; *size = 0;
    if (length > UINT_MAX) return 1;
    z_stream stream = {0};
    if (deflateInit2(&stream, Z_BEST_COMPRESSION, Z_DEFLATED, 15 + 16,
                     8, Z_DEFAULT_STRATEGY) != Z_OK) return 1;
    uLong bound = deflateBound(&stream, (uLong)length);
    if (bound > UINT_MAX || bound > SIZE_MAX) { deflateEnd(&stream); return 1; }
    void *bytes = malloc((size_t)bound);
    if (!bytes) { deflateEnd(&stream); return 1; }
    stream.next_in = (Bytef *)data; stream.avail_in = (uInt)length;
    stream.next_out = bytes; stream.avail_out = (uInt)bound;
    int code = deflate(&stream, Z_FINISH);
    size_t written = (size_t)stream.total_out;
    int closed = deflateEnd(&stream);
    if (code != Z_STREAM_END || closed != Z_OK) { free(bytes); return 1; }
    *output = bytes; *size = written;
    return 0;
}
void xeno_gzip_free(void *data) { free(data); }
