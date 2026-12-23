with Ada.Strings.Unbounded;

with Dasyure_JSON;

with Dasyure_Server_Config;
with Dasyure_Storage;

package Dasyure_Status_Projection is
   --  One canonical tag projection for both materialized and point responses.
   function Tag_Fields
     (Object : Dasyure_JSON.Value) return Dasyure_JSON.Value;

   function Build_Base
     (Object   : Dasyure_JSON.Value;
      Account  : Dasyure_JSON.Value) return Dasyure_JSON.Value;

   --  Build the single, viewer-neutral Mastodon status representation stored
   --  by local_delivery.  This helper performs no remote requests and owns no
   --  filesystem path.  Its result is safe to serve directly from a bounded
   --  materialized timeline read.
   function Build_Local
     (Config   : Dasyure_Server_Config.Server_Config;
      User     : Dasyure_Storage.User;
      Object   : Dasyure_JSON.Value) return Dasyure_JSON.Value;

   --  Materialize a local Announce as a distinct Mastodon status whose
   --  nested reblog is the already cached target.  The outer identity is the
   --  Announce activity, so Undo can tombstone the boost without hiding the
   --  original target status.
   function Build_Local_Reblog
     (Config   : Dasyure_Server_Config.Server_Config;
      User     : Dasyure_Storage.User;
      Announce : Dasyure_JSON.Value;
      Target   : Dasyure_JSON.Value) return Dasyure_JSON.Value;

   --  A remote Announce as a status of its own: the booster's account,
   --  the boosted post's projection inside it as the reblog.  The outer
   --  identity is the Announce, so its Undo takes the boost out and
   --  leaves the post alone.
   function Build_Remote_Reblog
     (Config    : Dasyure_Server_Config.Server_Config;
      Announce  : Dasyure_JSON.Value;
      Reblogged : Dasyure_JSON.Value) return Dasyure_JSON.Value;

   function Build_Remote_Account
     (Config   : Dasyure_Server_Config.Server_Config;
      Actor_ID : String) return Dasyure_JSON.Value;

   --  Materialized entries are viewer-neutral: "favourited"/"reblogged" are
   --  derived on read from the membership arrays maintained by counter
   --  deltas and the viewer's "@user@host" handle.  Nested "reblog" and
   --  "status" projections are overlaid too.
   procedure Overlay_Viewer
     (Projection    : in out Dasyure_JSON.Value;
      Viewer_Handle : String);

   --  Add viewer-dependent and relationship fields to an already constructed
   --  status without defining a second JSON shape.  Dasyure_MastoAPI uses
   --  this operation for point reads while local_delivery stores Build_Local.
   procedure Set_Runtime_Fields
     (Projection             : in out Dasyure_JSON.Value;
      Account                : Dasyure_JSON.Value;
      Media_Attachments      : Dasyure_JSON.Value;
      Mentions               : Dasyure_JSON.Value;
      Tags                   : Dasyure_JSON.Value;
      Emojis                 : Dasyure_JSON.Value;
      Reactions              : Dasyure_JSON.Value;
      Poll                   : Dasyure_JSON.Value;
      Status_ID              : String;
      Visibility             : String;
      In_Reply_To_ID         : String;
      In_Reply_To_Account_ID : String;
      Favourites_Count       : Natural;
      Favourited             : Boolean;
      Reblogs_Count          : Natural;
      Reblogged              : Boolean;
      Replies_Count          : Natural;
      Dislikes_Count         : Natural;
      Disliked               : Boolean;
      Bookmarked             : Boolean;
      Pinned                 : Boolean);

   function Revision
     (Projection : Dasyure_JSON.Value) return String;

   --  The status Object quotes, under "quote" as Mastodon's API has it:
   --  the quoted post as the store holds it now, or a state saying why
   --  it is not shown.  Build_Local and Build_Remote already do this; a
   --  status built from Build_Base asks for it.
   function With_Quote
     (Config     : Dasyure_Server_Config.Server_Config;
      Projection : Dasyure_JSON.Value;
      Object     : Dasyure_JSON.Value) return Dasyure_JSON.Value;

   --  The quote emptied when Reader blocked its author or its instance
   --  is blocked.  An empty Reader.UID checks the instance only.
   function Without_Blocked_Quote
     (Config     : Dasyure_Server_Config.Server_Config;
      Reader     : Dasyure_Storage.User;
      Projection : Dasyure_JSON.Value) return Dasyure_JSON.Value;

   --  A stored status whose quote was agreed to, refused or taken back
   --  since it was stored, shown as it is now; Changes gets what changed,
   --  for the entity tag.  Nested statuses too.
   procedure Refresh_Quote
     (Config     : Dasyure_Server_Config.Server_Config;
      Reader     : Dasyure_Storage.User;
      Projection : in out Dasyure_JSON.Value;
      Changes    : in out Ada.Strings.Unbounded.Unbounded_String);

private

   --  A remote status reaches a timeline only through the child
   --  Dasyure_Status_Projection.Timeline, which reads the author first
   --  and names the communities: keeping these here makes any other path
   --  a compile error.

   --  The author of a status: attributedTo, the Person among several
   --  (PeerTube), or the activity's actor.
   function Actor_ID (Object : Dasyure_JSON.Value) return String;

   --  Viewer-neutral projection of a cached remote status; no network I/O.
   --  An author missing from storage shows as the last segment of its URL.
   function Build_Remote
     (Config   : Dasyure_Server_Config.Server_Config;
      Object   : Dasyure_JSON.Value) return Dasyure_JSON.Value;
end Dasyure_Status_Projection;
