# W3C ActivityPub References

Remote emoji support is checked against these normative references:

- ActivityPub: https://www.w3.org/TR/activitypub/
- ActivityStreams 2.0 Core: https://www.w3.org/TR/activitystreams-core/
- ActivityStreams 2.0 Vocabulary: https://www.w3.org/TR/activitystreams-vocabulary/

Relevant ActivityStreams vocabulary points:

- `tag` can associate an object with any ActivityStreams Object or Link.
- `icon` is a standard Object property.
- `url` identifies a representation of an object.
- `mediaType` describes the content type for an Object or Link representation.

For remote custom emoji, Stabbypossum stores inbound `Emoji` tags as local
dereferenceable image resources and keeps the shortcode-to-local-URL mapping in
the instance registry.
