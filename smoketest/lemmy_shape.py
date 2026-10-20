"""What Lemmy 0.19.11 can read, field by field.

Lemmy reads an activity into Rust structs with serde, and an object whose
shape matches none of them is refused whole with a 400 that names no field
("data did not match any variant of untagged enum ...").  These checks are
those structs, from crates/apub/src/protocol in the 0.19.11 tag: a field the
struct does not name is ignored, a field it names must have its type, and
null is only an absent Option.  The files in lemmy-0.19.11/ are Lemmy's own
examples of the same activities (crates/apub/assets/lemmy/activities): they
must pass, or these checks are wrong, not Stabbypossum.
"""
import json
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

FIXTURES = Path(__file__).with_name("lemmy-0.19.11")


class Shape(Exception):
    pass


def _url(value, where: str) -> None:
    if not isinstance(value, str):
        raise Shape(f"{where}: not a URL: {value!r}")
    parts = urlsplit(value)
    if not parts.scheme or not (parts.netloc or parts.scheme in ("urn", "mailto")):
        raise Shape(f"{where}: not a URL: {value!r}")


def _one_or_many(obj: dict, name: str, where: str, *, required: bool) -> None:
    """deserialize_one_or_many: a URL or a list of URLs; with `default`
    absent is empty, but null is neither."""
    if name not in obj:
        if required:
            raise Shape(f"{where}.{name}: missing")
        return
    value = obj[name]
    for index, item in enumerate(value if isinstance(value, list) else [value]):
        _url(item, f"{where}.{name}[{index}]")


def _option(obj: dict, name: str, where: str, check) -> None:
    if obj.get(name) is not None:
        check(obj[name], f"{where}.{name}")


def _string(value, where: str) -> None:
    if not isinstance(value, str):
        raise Shape(f"{where}: not a string: {value!r}")


def _bool(value, where: str) -> None:
    if not isinstance(value, bool):
        raise Shape(f"{where}: not a boolean: {value!r}")


def _date(value, where: str) -> None:
    _string(value, where)
    try:
        datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise Shape(f"{where}: not an RFC 3339 date: {value!r}") from None


def _enum(*names: str):
    def check(value, where: str) -> None:
        if value not in names:
            raise Shape(f"{where}: {value!r} is none of {names}")
    return check


def _language(value, where: str) -> None:
    """LanguageTag: {identifier, name}.  The bare "en" Mastodon writes is not one."""
    if not isinstance(value, dict):
        raise Shape(f"{where}: LanguageTag is an object with identifier and name, not {value!r}")
    _string(value.get("identifier"), f"{where}.identifier")
    _string(value.get("name"), f"{where}.name")


def _image_object(value, where: str) -> None:
    if not isinstance(value, dict):
        raise Shape(f"{where}: not an object")
    _enum("Image")(value.get("type"), f"{where}.type")
    _url(value.get("url"), f"{where}.url")


def _attachments(value, where: str) -> None:
    """Vec<Attachment>, untagged: a Link (href), an Image or a Document (url)."""
    if not isinstance(value, list):
        raise Shape(f"{where}: not a list")
    for index, item in enumerate(value):
        at = f"{where}[{index}]"
        if not isinstance(item, dict):
            raise Shape(f"{at}: not an object")
        kind = item.get("type")
        if kind == "Link" and isinstance(item.get("href"), str):
            _url(item["href"], f"{at}.href")
            _option(item, "mediaType", at, _string)
        elif kind in ("Image", "Document"):
            _url(item.get("url"), f"{at}.url")
            _option(item, "name", at, _string)
            if kind == "Document":
                _option(item, "mediaType", at, _string)
        else:
            raise Shape(f"{at}: neither Link, Image nor Document: {kind!r}")


_MEDIA_MARKDOWN_OR_HTML = _enum("text/markdown", "text/html")


def _source_ok(value) -> bool:
    """Source sits under deserialize_skip_error: a bad one is dropped, not refused."""
    return (isinstance(value, dict) and isinstance(value.get("content"), str)
            and value.get("mediaType") == "text/markdown")


def _object(value, where: str) -> dict:
    if not isinstance(value, dict):
        raise Shape(f"{where}: not an object: {value!r}")
    return value


def page(obj, where: str = "object") -> None:
    obj = _object(obj, where)
    _enum("Page", "Article", "Note", "Video", "Event")(obj.get("type"), f"{where}.type")
    _url(obj.get("id"), f"{where}.id")
    if isinstance(obj.get("attributedTo"), list):
        for index, item in enumerate(obj["attributedTo"]):
            _enum("Person", "Group")(_object(item, f"{where}.attributedTo[{index}]").get("type"),
                                     f"{where}.attributedTo[{index}].type")
            _url(item.get("id"), f"{where}.attributedTo[{index}].id")
    else:
        _url(obj.get("attributedTo"), f"{where}.attributedTo")
    _one_or_many(obj, "to", where, required=False)
    # deserialize_not_present: a post that says inReplyTo, even null, is a comment.
    if "inReplyTo" in obj:
        raise Shape(f"{where}.inReplyTo: present ({obj['inReplyTo']!r}), so it is not a post")
    _option(obj, "name", where, _string)
    _one_or_many(obj, "cc", where, required=False)
    _option(obj, "content", where, _string)
    _option(obj, "mediaType", where, _MEDIA_MARKDOWN_OR_HTML)
    if "attachment" in obj:
        _attachments(obj["attachment"], f"{where}.attachment")
    _option(obj, "image", where, _image_object)
    _option(obj, "sensitive", where, _bool)
    _option(obj, "published", where, _date)
    _option(obj, "updated", where, _date)
    _option(obj, "language", where, _language)
    _option(obj, "audience", where, _url)


def note(obj, where: str = "object") -> None:
    obj = _object(obj, where)
    _enum("Note")(obj.get("type"), f"{where}.type")
    _url(obj.get("id"), f"{where}.id")
    _url(obj.get("attributedTo"), f"{where}.attributedTo")
    _one_or_many(obj, "to", where, required=True)
    _one_or_many(obj, "cc", where, required=False)
    _string(obj.get("content"), f"{where}.content")
    _url(obj.get("inReplyTo"), f"{where}.inReplyTo")
    _option(obj, "mediaType", where, _MEDIA_MARKDOWN_OR_HTML)
    _option(obj, "published", where, _date)
    _option(obj, "updated", where, _date)
    if "tag" in obj and not isinstance(obj["tag"], list):
        raise Shape(f"{where}.tag: not a list")
    _option(obj, "distinguished", where, _bool)
    _option(obj, "language", where, _language)
    _option(obj, "audience", where, _url)
    if "attachment" in obj:
        _attachments(obj["attachment"], f"{where}.attachment")


def _create_or_update(act: dict, body) -> None:
    _url(act.get("actor"), "actor")
    _one_or_many(act, "to", "activity", required=True)
    _one_or_many(act, "cc", "activity", required=True)
    _url(act.get("id"), "id")
    _option(act, "audience", "activity", _url)
    body(act.get("object"))


def _vote(act: dict, where: str = "activity") -> None:
    _url(act.get("actor"), f"{where}.actor")
    _url(act.get("object"), f"{where}.object")
    _url(act.get("id"), f"{where}.id")
    _option(act, "audience", where, _url)


def _follow(act: dict, where: str = "activity") -> None:
    _url(act.get("actor"), f"{where}.actor")
    _url(act.get("object"), f"{where}.object")
    _url(act.get("id"), f"{where}.id")


def _delete(act: dict, where: str = "activity") -> None:
    _url(act.get("actor"), f"{where}.actor")
    _one_or_many(act, "to", where, required=True)
    target = act.get("object")
    if isinstance(target, dict):
        _url(target.get("id"), f"{where}.object.id")
    else:
        _url(target, f"{where}.object")
    _url(act.get("id"), f"{where}.id")
    _option(act, "audience", where, _url)
    _one_or_many(act, "cc", where, required=False)
    _option(act, "summary", where, _string)
    _option(act, "removeData", where, _bool)


def _first_variant(variants, *args) -> None:
    """An untagged enum: the first variant that reads wins; if none does,
    the whole activity is refused.  Every reason is kept for the report."""
    reasons = []
    for variant in variants:
        try:
            variant(*args)
            return
        except Shape as reason:
            reasons.append(f"{variant.__name__}: {reason}")
    raise Shape("; ".join(reasons))


def _comment(act: dict) -> None:
    _create_or_update(act, note)


def _post(act: dict) -> None:
    _create_or_update(act, page)


def _undo(act: dict) -> None:
    _url(act.get("actor"), "actor")
    _url(act.get("id"), "id")
    inner = _object(act.get("object"), "object")
    kind = inner.get("type")
    if kind in ("Like", "Dislike"):
        _vote(inner, "object")
    elif kind == "Follow":
        _follow(inner, "object")
    elif kind == "Delete":
        _one_or_many(act, "to", "activity", required=True)
        _delete(inner, "object")
    else:
        raise Shape(f"object.type: Lemmy undoes no {kind!r}")


def check(act) -> None:
    """Raise Shape when Lemmy 0.19.11 would refuse this activity."""
    act = _object(act, "activity")
    kind = act.get("type")
    if kind in ("Create", "Update"):
        _first_variant((_comment, _post), act)
    elif kind in ("Like", "Dislike"):
        _vote(act)
    elif kind == "Follow":
        _follow(act)
    elif kind == "Undo":
        _undo(act)
    elif kind == "Delete":
        _delete(act)
    else:
        raise Shape(f"type: Lemmy reads no {kind!r} from a person")


def self_test() -> None:
    """Lemmy's own examples pass, and the two shapes that cost a 400 in
    production fail: a post saying inReplyTo, and a scalar language."""
    for path in sorted(FIXTURES.glob("*.json")):
        try:
            check(json.loads(path.read_text()))
        except Shape as reason:
            raise AssertionError(f"Lemmy's own {path.name} fails the Lemmy checks: {reason}") from None
    post = json.loads((FIXTURES / "create_page.json").read_text())
    for field, value in (("inReplyTo", None), ("language", "en")):
        broken = json.loads(json.dumps(post))
        broken["object"][field] = value
        try:
            check(broken)
        except Shape:
            continue
        raise AssertionError(f"the Lemmy checks let a post with {field}={value!r} through")
