/* Thin SAX1 push-parser bridge over libxml2. All parser state lives in the
 * Ada context the caller passes as user_data; this file owns no state of
 * its own beyond the parser context libxml2 itself allocates. Every SAX
 * callback is implemented in Ada (exported with the exact C names below)
 * so this file only wires libxml2's classic (non-namespace) SAX1 handler
 * table to them. No entity resolution callback is installed, so external
 * entities are never fetched or substituted regardless of a document's
 * DOCTYPE; internalSubset additionally lets the Ada side reject any
 * DOCTYPE outright, matching the pre-existing "reject all DTDs" policy. */
#include <libxml/parser.h>
#include <string.h>
#include <strings.h>

extern void xeno_xml_on_start_element(void *ctx, const xmlChar *name, const xmlChar **atts);
extern void xeno_xml_on_end_element(void *ctx, const xmlChar *name);
extern void xeno_xml_on_characters(void *ctx, const xmlChar *ch, int len);
extern void xeno_xml_on_ignorable_whitespace(void *ctx, const xmlChar *ch, int len);
extern void xeno_xml_on_comment(void *ctx, const xmlChar *value);
extern void xeno_xml_on_pi(void *ctx, const xmlChar *target, const xmlChar *data);
extern void xeno_xml_on_internal_subset(void *ctx, const xmlChar *name,
                                         const xmlChar *external_id, const xmlChar *system_id);
extern void xeno_xml_on_problem(void *ctx);

static void trampoline_warning(void *ctx, const char *msg, ...) { (void) msg; xeno_xml_on_problem(ctx); }
static void trampoline_error(void *ctx, const char *msg, ...) { (void) msg; xeno_xml_on_problem(ctx); }
static void trampoline_fatal(void *ctx, const char *msg, ...) { (void) msg; xeno_xml_on_problem(ctx); }

static xmlSAXHandler xeno_handler = {
    .internalSubset = xeno_xml_on_internal_subset,
    .isStandalone = NULL,
    .hasInternalSubset = NULL,
    .hasExternalSubset = NULL,
    .resolveEntity = NULL,
    .getEntity = NULL,
    .entityDecl = NULL,
    .notationDecl = NULL,
    .attributeDecl = NULL,
    .elementDecl = NULL,
    .unparsedEntityDecl = NULL,
    .setDocumentLocator = NULL,
    .startDocument = NULL,
    .endDocument = NULL,
    .startElement = xeno_xml_on_start_element,
    .endElement = xeno_xml_on_end_element,
    .reference = NULL,
    .characters = xeno_xml_on_characters,
    .ignorableWhitespace = xeno_xml_on_ignorable_whitespace,
    .processingInstruction = xeno_xml_on_pi,
    .comment = xeno_xml_on_comment,
    .warning = trampoline_warning,
    .error = trampoline_error,
    .fatalError = trampoline_fatal,
    .getParameterEntity = NULL,
    .cdataBlock = NULL,
    .externalSubset = NULL,
    .initialized = 1,
};

/* Creates a push-parser context bound to Ada_Context as its user_data.
 * Returns NULL on allocation failure. */
void *xeno_xml_create(void *ada_context) {
    return xmlCreatePushParserCtxt(&xeno_handler, ada_context, NULL, 0, NULL);
}

/* Feeds one chunk. Returns the underlying libxml2 error code (0 = ok).
 * A context already stopped (via xeno_xml_stop) safely accepts and
 * ignores further chunks. */
int xeno_xml_feed(void *ctxt, const char *data, unsigned long length, int terminate) {
    xmlParserCtxtPtr p = (xmlParserCtxtPtr) ctxt;
    if (p->instate != XML_PARSER_EOF) {
        return xmlParseChunk(p, data, (int) length, terminate);
    }
    return 0;
}

/* Cleanly halts parsing from within (or after) a callback. Safe to call
 * more than once. */
void xeno_xml_stop(void *ctxt) {
    xmlStopParser((xmlParserCtxtPtr) ctxt);
}

int xeno_xml_well_formed(void *ctxt) {
    return ((xmlParserCtxtPtr) ctxt)->wellFormed;
}

void xeno_xml_free(void *ctxt) {
    xmlFreeParserCtxt((xmlParserCtxtPtr) ctxt);
}

/* NULL-terminated (name, value) pairs; returns NULL if absent. Matching is
 * ASCII case-insensitive, exactly like the previous XMLAda-based lookup
 * (which compared lower-cased local-name/qname against a lower-cased
 * caller-supplied name). */
const xmlChar *xeno_xml_attr_value(const xmlChar **atts, const char *name) {
    if (!atts) return NULL;
    for (int i = 0; atts[i] != NULL && atts[i + 1] != NULL; i += 2) {
        if (strcasecmp((const char *) atts[i], name) == 0) {
            return atts[i + 1];
        }
    }
    return NULL;
}

/* Sum of every attribute name/value byte length, for the caller's own
 * bounded-input accounting -- mirrors what the previous SAX-based reader
 * charged for an element's attribute list. */
unsigned long xeno_xml_attrs_total_bytes(const xmlChar **atts) {
    unsigned long total = 0;
    if (!atts) return 0;
    for (int i = 0; atts[i] != NULL && atts[i + 1] != NULL; i += 2) {
        total += (unsigned long) strlen((const char *) atts[i]);
        total += (unsigned long) strlen((const char *) atts[i + 1]);
    }
    return total;
}
