/*  SPDX-FileCopyrightText: Uriel Fanelli <uriel@keinpfusch.net>
 *  SPDX-License-Identifier: EUPL-1.2
 *
 *  Markdown to HTML, by way of cmark-gfm.
 *
 *  What stood here before was a hundred and sixty lines of Ada that knew
 *  about images, "# " and paragraphs, and left everything else on the
 *  page as the author had typed it: a post read **bold** with the stars
 *  showing.  Markdown is a larger language than it looks, and the way to
 *  get all of it right is not to write it again.
 *
 *  Four extensions are attached, which is what makes this GitHub
 *  Markdown rather than plain CommonMark: tables, strikethrough,
 *  autolinks, task lists.  The fifth, tagfilter, is the reason raw HTML
 *  can be allowed at all -- see below.
 */

#include <stdlib.h>
#include <string.h>

#include <cmark-gfm.h>
#include <cmark-gfm-core-extensions.h>

/*  CMARK_OPT_UNSAFE lets the author's own HTML through instead of
 *  replacing it with a comment.  The author here is a local account and the
 *  result is sanitized before it is shown, so the same choice holds:
 *  a renderer that swallows the author.s own markup is wrong.  The danger of
 *  raw HTML is handled by the tagfilter extension rather than by
 *  refusing all of it: tagfilter is GitHub's own list, and it neuters
 *  exactly the tags that turn a document into a program -- script,
 *  iframe, style, textarea, title, xmp, noembed, noframes, plaintext.
 *  So <br> survives and <iframe> comes out as text.
 *
 *  GITHUB_PRE_LANG puts the language on <pre> rather than on <code>,
 *  which is what every highlighter expects to find.
 */
static const char *const EXTENSIONS[] = {
    "table", "strikethrough", "autolink", "tagfilter", "tasklist", NULL};

/*  Returns freshly allocated HTML, or NULL.  The caller must hand the
 *  pointer back to stabbypossum_markdown_free and to nothing else.
 */
char *stabbypossum_markdown_to_html(const char *text, size_t length)
{
    static int registered = 0;
    cmark_parser *parser;
    cmark_node *document;
    char *html;
    int options;
    int index;

    if (text == NULL) {
        return NULL;
    }

    if (!registered) {
        cmark_gfm_core_extensions_ensure_registered();
        registered = 1;
    }

    options = CMARK_OPT_UNSAFE | CMARK_OPT_GITHUB_PRE_LANG;

    parser = cmark_parser_new(options);
    if (parser == NULL) {
        return NULL;
    }

    for (index = 0; EXTENSIONS[index] != NULL; index++) {
        cmark_syntax_extension *extension =
            cmark_find_syntax_extension(EXTENSIONS[index]);

        /*  A missing extension is not fatal: the post still renders,
         *  with one feature fewer, which beats refusing to serve it.
         */
        if (extension != NULL) {
            cmark_parser_attach_syntax_extension(parser, extension);
        }
    }

    cmark_parser_feed(parser, text, length);
    document = cmark_parser_finish(parser);
    if (document == NULL) {
        cmark_parser_free(parser);
        return NULL;
    }

    html = cmark_render_html(document, options,
                             cmark_parser_get_syntax_extensions(parser));

    cmark_node_free(document);
    cmark_parser_free(parser);
    return html;
}

void stabbypossum_markdown_free(char *html)
{
    if (html != NULL) {
        free(html);
    }
}
