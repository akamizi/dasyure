/* Experimental, process-exclusive Jansson owner. Never link with other callers
 * of Jansson: allocator hooks are global. Install once, use per-thread arenas.
 * Documents own their arenas; temporary transactions free theirs on return.
 * No callback enters Ada. */
#include <jansson.h>
#include <pthread.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>

/* Matches JSON_Limits.Max_Input. Ingress and persisted page limits are
 * enforced by their callers; this ceiling also permits candidate pages. */
#define XENO_JSON_MAX_INPUT 4194304

/* An arena grows by chunks on demand up to its budget: a scalar or a small
 * object costs a few kilobytes, not the whole budget up front. */
struct chunk { struct chunk *next; size_t used, size; unsigned char data[]; };
struct arena { struct chunk *head; size_t total, budget; int exhausted; };
static _Thread_local struct arena *current;
static pthread_once_t once = PTHREAD_ONCE_INIT;
#define XENO_ARENA_FIRST_CHUNK 16384

static void arena_init(struct arena *arena, size_t budget) {
    *arena = (struct arena){NULL, 0, budget, 0};
}
static void arena_free(struct arena *arena) {
    for (struct chunk *chunk = arena->head; chunk;) {
        struct chunk *next = chunk->next;
        free(chunk);
        chunk = next;
    }
    arena->head = NULL; arena->total = 0;
}
static void *allocate(size_t size) {
    const size_t alignment = _Alignof(max_align_t);
    if (!current) return NULL;
    struct chunk *chunk = current->head;
    size_t padding = chunk ? (alignment - chunk->used % alignment) % alignment : 0;
    if (!chunk || size > chunk->size - chunk->used - padding) {
        size_t want = chunk ? chunk->size * 2 : XENO_ARENA_FIRST_CHUNK;
        if (want < size + alignment) want = size + alignment;
        if (want > current->budget - current->total) want = current->budget - current->total;
        if (want < size + alignment) { current->exhausted = 1; return NULL; }
        struct chunk *fresh = malloc(sizeof *fresh + want);
        if (!fresh) { current->exhausted = 1; return NULL; }
        fresh->next = current->head; fresh->used = 0; fresh->size = want;
        current->head = fresh; current->total += want;
        chunk = fresh; padding = 0;
    }
    void *result = chunk->data + chunk->used + padding;
    chunk->used += padding + size;
    return result;
}
static void release(void *pointer) { (void)pointer; }
static void initialize(void) { json_set_alloc_funcs(allocate, release); }
struct output { char *data; size_t used, size; int overflow; };
static int emit(const char *data, size_t length, void *opaque) {
    struct output *out = opaque;
    if (length > out->size - out->used) { out->overflow = 1; return -1; }
    if (out->data) memcpy(out->data + out->used, data, length);
    out->used += length;
    return 0;
}

int xeno_json_normalize(const char *input, size_t length, char *output,
                        size_t capacity, size_t budget, size_t *last) {
    *last = 0;
    if (current || !budget || budget > 8388608 || length > XENO_JSON_MAX_INPUT) return 5;
    if (pthread_once(&once, initialize)) return 5;
    struct arena arena;
    arena_init(&arena, budget);
    current = &arena;
    json_error_t error;
    json_t *root = json_loadb(input, length,
        JSON_REJECT_DUPLICATES | JSON_DECODE_ANY | JSON_ALLOW_NUL, &error);
    int result;
    struct output out = {output, 0, capacity, 0};
    if (!root) result = arena.exhausted ? 2 : 1;
    else if (!json_is_object(root) && !json_is_array(root)) result = 4;
    else if (json_dump_callback(root, emit, &out, JSON_COMPACT))
        result = arena.exhausted ? 2 : (out.overflow ? 3 : 5);
    else { result = 0; *last = out.used; }
    json_decref(root);
    current = NULL;
    arena_free(&arena);
    return result;
}

/* Immutable document owner: children borrow nodes but retain the whole arena.
 * Reference counting is atomic; no mutable json_t is exposed outside this shim.
 * Mutation support must preserve this ownership contract, not mix allocators. */
struct document { struct arena arena; json_t *root; atomic_size_t refs; };
int xeno_json_open(const char *input, size_t length, size_t budget,
                   void **owner, void **node) {
    *owner = NULL; *node = NULL;
    if (current || !budget || budget > 8388608 || length > XENO_JSON_MAX_INPUT) return 5;
    if (pthread_once(&once, initialize)) return 5;
    struct document *doc = malloc(sizeof *doc);
    if (!doc) return 2;
    arena_init(&doc->arena, budget);
    atomic_init(&doc->refs, 1);
    current = &doc->arena;
    json_error_t error;
    doc->root = json_loadb(input, length,
        JSON_REJECT_DUPLICATES | JSON_DECODE_ANY | JSON_ALLOW_NUL, &error);
    current = NULL;
    if (!doc->root) {
        int code = doc->arena.exhausted ? 2 : 1;
        arena_free(&doc->arena); free(doc); return code;
    }
    *owner = doc; *node = doc->root;
    return 0;
}
void xeno_json_retain(void *owner) {
    if (owner) atomic_fetch_add_explicit(&((struct document *)owner)->refs,
                                        1, memory_order_relaxed);
}
void xeno_json_release(void *owner) {
    if (!owner) return;
    struct document *doc = owner;
    if (atomic_fetch_sub_explicit(&doc->refs, 1, memory_order_acq_rel) == 1) {
        json_decref(doc->root);
        arena_free(&doc->arena); free(doc);
    }
}
int xeno_json_kind(const json_t *node) {
    if (!node || json_is_null(node)) return 0;
    if (json_is_boolean(node)) return 1;
    if (json_is_integer(node)) return 2;
    if (json_is_real(node)) return 3;
    if (json_is_string(node)) return 4;
    if (json_is_array(node)) return 5;
    return 6;
}
void *xeno_json_field(const json_t *node, const char *name, size_t length) {
    return json_object_getn(node, name, length);
}
size_t xeno_json_length(const json_t *node) {
    if (json_is_array(node)) return json_array_size(node);
    if (json_is_string(node)) return json_string_length(node);
    return json_object_size(node);
}
void *xeno_json_element(const json_t *node, size_t index) {
    return json_array_get(node, index);
}
int xeno_json_string(const json_t *node, char *output, size_t capacity) {
    if (!json_is_string(node) || json_string_length(node) > capacity) return 0;
    memcpy(output, json_string_value(node), json_string_length(node));
    return 1;
}
long long xeno_json_integer(const json_t *node) { return json_integer_value(node); }
double xeno_json_real(const json_t *node) { return json_real_value(node); }
int xeno_json_boolean(const json_t *node) { return json_is_true(node); }

int xeno_json_create(int kind, const char *text, size_t length,
                     long long integer, double real, size_t budget,
                     void **owner, void **node) {
    *owner = NULL; *node = NULL;
    if (current || !budget || budget > 8388608 || length > XENO_JSON_MAX_INPUT) return 5;
    if (pthread_once(&once, initialize)) return 5;
    struct document *doc = malloc(sizeof *doc);
    if (!doc) return 2;
    arena_init(&doc->arena, budget);
    atomic_init(&doc->refs, 1);
    current = &doc->arena;
    switch (kind) {
        case 0: doc->root = json_null(); break;
        case 1: doc->root = json_boolean(integer != 0); break;
        case 2: doc->root = json_integer(integer); break;
        case 3: doc->root = json_real(real); break;
        case 4: doc->root = json_stringn(text, length); break;
        case 5: doc->root = json_array(); break;
        case 6: doc->root = json_object(); break;
        default: doc->root = NULL; break;
    }
    int result = doc->root ? 0 : (doc->arena.exhausted ? 2 : 1);
    current = NULL;
    if (result) {
        json_decref(doc->root);
        arena_free(&doc->arena); free(doc); return result;
    }
    *owner = doc; *node = doc->root;
    return 0;
}

void *xeno_json_first(json_t *node) { return json_object_iter(node); }
void *xeno_json_next(json_t *node, void *iter) { return json_object_iter_next(node, iter); }
size_t xeno_json_key_size(void *iter) { return json_object_iter_key_len(iter); }
int xeno_json_key(void *iter, char *output, size_t capacity) {
    if (!iter || json_object_iter_key_len(iter) > capacity) return 0;
    memcpy(output, json_object_iter_key(iter), json_object_iter_key_len(iter));
    return 1;
}
void *xeno_json_iter_value(void *iter) { return json_object_iter_value(iter); }

/* Dump scratch must NOT use the document arena: repeated writes must neither
 * grow it nor mutate it concurrently. NULL output measures without storing. */
int xeno_json_dump(const json_t *node, char *output, size_t capacity,
                   size_t budget, size_t *last) {
    *last = 0;
    if (current || !budget || budget > 8388608) return 5;
    if (pthread_once(&once, initialize)) return 5;
    struct arena scratch;
    arena_init(&scratch, budget);
    current = &scratch;
    struct output out = {output, 0, capacity, 0};
    int status = json_dump_callback(node ? node : json_null(), emit, &out,
                                   JSON_COMPACT | JSON_ENCODE_ANY);
    int result = status ? (scratch.exhausted ? 2 : (out.overflow ? 3 : 5)) : 0;
    if (!result) *last = out.used;
    current = NULL;
    arena_free(&scratch);
    return result;
}

/* Immutable transformations: all nodes are copied into the result arena.
 * A result never retains pointers into another document, and cannot create
 * cycles, even when inserting a parent into one of its children. */
static int valid_depth(const json_t *node, size_t depth) {
    if (!json_is_array(node) && !json_is_object(node)) return 1;
    if (depth >= 64) return 0;
    if (json_is_array(node)) {
        for (size_t i = 0; i < json_array_size(node); ++i)
            if (!valid_depth(json_array_get(node, i), depth + 1)) return 0;
    } else {
        for (void *it = json_object_iter((json_t *)node); it;
             it = json_object_iter_next((json_t *)node, it))
            if (!valid_depth(json_object_iter_value(it), depth + 1)) return 0;
    }
    return 1;
}

/* operation: 0=set field, 1=remove field, 2=append array element. */
int xeno_json_transform(const json_t *node, const json_t *value,
                        const char *name, size_t length, int operation,
                        size_t budget, void **owner, void **result_node) {
    *owner = NULL; *result_node = NULL;
    if (current || !budget || budget > 8388608 || length > XENO_JSON_MAX_INPUT) return 5;
    if (operation < 0 || operation > 2) return 5;
    if ((operation == 2 && !json_is_array(node)) ||
        (operation != 2 && !json_is_object(node))) return 4;
    if (pthread_once(&once, initialize)) return 5;
    struct document *doc = malloc(sizeof *doc);
    if (!doc) return 2;
    arena_init(&doc->arena, budget);
    atomic_init(&doc->refs, 1);
    current = &doc->arena;
    doc->root = json_deep_copy(node);
    int result = 0;
    if (!doc->root) result = 2;
    else if (operation == 1) {
        /* Removing an absent field is idempotent. */
        if (json_object_getn(doc->root, name, length))
            json_object_deln(doc->root, name, length);
    } else {
        json_t *copy = json_deep_copy(value ? value : json_null());
        if (!copy) result = 2;
        /* _new consumes copy on both success and failure. */
        else if (operation == 2 ? json_array_append_new(doc->root, copy)
                 : json_object_setn_new(doc->root, name, length, copy))
            result = doc->arena.exhausted ? 2 : 1;
    }
    if (!result && !valid_depth(doc->root, 0)) result = 7;
    /* No serialization here just to measure: the arena budget bounds the
     * document and xeno_json_dump enforces the output ceiling when the
     * document is actually written. */
    current = NULL;
    if (result) {
        json_decref(doc->root);
        arena_free(&doc->arena); free(doc);
        return result;
    }
    *owner = doc; *result_node = doc->root;
    return 0;
}

/* In-place counterpart of xeno_json_transform for a document held by exactly
 * one handle: no aliases can observe the change, so nothing is copied except
 * the inserted value (into this document's arena).  Returns 6 when the
 * document is shared; the caller then takes the copying path.  On a depth
 * failure the insertion is undone so the document stays as it was. */
int xeno_json_mutate(void *owner, json_t *node, const json_t *value,
                     const char *name, size_t length, int operation) {
    if (current || !owner || !node || length > XENO_JSON_MAX_INPUT) return 5;
    if (operation < 0 || operation > 2) return 5;
    struct document *doc = owner;
    if (atomic_load_explicit(&doc->refs, memory_order_acquire) != 1) return 6;
    if ((operation == 2 && !json_is_array(node)) ||
        (operation != 2 && !json_is_object(node))) return 4;
    if (pthread_once(&once, initialize)) return 5;
    current = &doc->arena;
    int result = 0;
    if (operation == 1) {
        if (json_object_getn(node, name, length))
            json_object_deln(node, name, length);
    } else {
        json_t *copy = json_deep_copy(value ? value : json_null());
        if (!copy) result = 2;
        else if (operation == 2 ? json_array_append_new(node, copy)
                 : json_object_setn_new(node, name, length, copy))
            result = doc->arena.exhausted ? 2 : 1;
        else if (!valid_depth(doc->root, 0)) {
            if (operation == 2) json_array_remove(node, json_array_size(node) - 1);
            else json_object_deln(node, name, length);
            result = 7;
        }
    }
    current = NULL;
    /* An exhausted document budget is not final: the caller retries on the
     * copying path with its own budget, so the flag must not linger. */
    if (result == 2) doc->arena.exhausted = 0;
    return result;
}
