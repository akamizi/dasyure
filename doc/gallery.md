# The gallery

`/admin/gallery`, "Gallery" in the menu, has the photos a user chose to see
again: one post at a time, by hand. Nothing gets there by itself, so a picture
that only goes with an article stays out.

The starting idea is [littleFedi](https://littlefedi.org/)'s, whose Gallery
shows every post with pictures or videos. This one differs: only what was
chosen, only photos, and only for who chose them.

## Choosing

A post with a picture has "Add to gallery" under it; once chosen, the button
says "Remove from gallery". Of a boost it is the original post that is chosen. A
post with more photos enters with all of them; its videos and audio do not.

## The page

The photos are whole, never cropped, in rows, under the month their post was
published in. A click opens one large, with its author, date and text and the
way to the post; the arrows, on the page or on the keyboard, go to the next and
the previous one.

A photo marked as sensitive is covered until it is clicked. One that no longer
loads leaves a box with its description, its author and a button to take it out.

## The author decides

The gallery is private: nobody else is shown it or told what is in it, and the
author is not notified.

No photo is copied. The server keeps which posts were chosen; the photos are
loaded from where their author published them, and the post is read as it is now:

- a post its author edits is shown as edited, and without pictures it is not
  shown;
- a post its author deletes, or the administrator removes, is gone from the
  gallery too;
- the posts of someone blocked are not shown, and come back if the block is
  removed.

A post hidden from Home stays in the gallery: it was chosen to be seen again.
So does a photo to followers when you no longer follow its author.
A chosen post is not removed by the clean-up of old posts, until it is taken
out.

## The files

`user/<uid>/gallery/` has a file for each post, named with the MD5 of its id:

```json
{"id": "<id>", "published": 1798000000, "chosen": 1798000100}
```

`published` gives the order; when the post has no date, or one yet to come, it
is the time of the choice. The version of the data does not change: without this
folder everything else works, and the gallery is empty.

## Routes

All three need a signed-in user.

| Route | Answer |
|---|---|
| `GET /api/v1/dasyure/gallery` | the chosen posts, the last published first |
| `POST /api/v1/dasyure/gallery/add` | `{"in_gallery": true}` |
| `POST /api/v1/dasyure/gallery/remove` | `{"in_gallery": false}` |

The body of the two `POST` is `{"id": "<post>"}`. A post without pictures is
refused with 422.

The list answers `{"total": n, "items": [{"published": n, "status": {...}}]}`,
40 posts a page; `total` counts the photos and is only on the first page. The next
page is in the `Link` header.

A post with pictures has `in_gallery` for the user who is reading, and nobody
else.

## Limits

- When the author's server closes, the photo is lost.
- When a server deletes a post without saying so, the post stays here; its
  photo usually no longer loads.
