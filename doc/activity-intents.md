# Activity intents (FEP-3b86)

A page on another site can show a Follow, Like, Share or Reply button
to someone whose account is here. The page reads the account's
WebFinger, finds the link for the action, and sends the visitor to it.

## The links

Every account's WebFinger carries them, and so does the instance's own,
the "@application" of the FEP: `acct:<host>@<host>` or `https://<host>/`.
The instance has no actor; its answer holds these links and nothing
else. The links are the same for every account, since each page asks
the visitor who they are.

| rel `https://w3id.org/fep/3b86/…` | template |
|---|---|
| `Create` | `/share?text={content}&inReplyTo={inReplyTo}&on-success=…&on-cancel=…` |
| `Follow` | `/authorize_interaction?action=Follow&uri={object}&on-success=…&on-cancel=…` |
| `Like` | the same, `action=Like` |
| `Announce` | the same, `action=Announce` |
| `Dislike` | the same, `action=Dislike`, for groups that count them |
| `Object` | `/authorize_interaction?uri={object}` |

The OStatus `subscribe` link stays, for the sites that only know it.

## What happens

1. The page asks the visitor's login, with the action already chosen.
   `Object` opens the thing: it goes to the search, which fetches it
   when it is not here yet.
2. The visitor's own confirmation page names the action and the thing.
   Nothing is done until they press the button, signed in, from our
   own page: a GET never acts.
3. `Create` opens Home with the text in the compose box, as an answer
   to `inReplyTo` when the link names one. It is posted when the
   visitor presses Post, or not at all.

## The way back

`on-success` and `on-cancel` say where the visitor goes when the action
is done or abandoned. `(close)` closes the window. An https address is
not redirected to: `/leave` shows it, with a link the visitor follows
or not, so this server cannot be made to send people to a page they did
not see named. Anything else ends on a plain "Done".
