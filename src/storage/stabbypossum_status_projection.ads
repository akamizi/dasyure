with Stabbypossum_JSON;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Status_Projection is
   --  One canonical tag projection for both materialized and point responses.
   function Tag_Fields
     (Object : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   function Build_Base
     (Object   : Stabbypossum_JSON.Value;
      Account  : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   --  Build the single, viewer-neutral Mastodon status representation stored
   --  by local_delivery.  This helper performs no remote requests and owns no
   --  filesystem path.  Its result is safe to serve directly from a bounded
   --  materialized timeline read.
   function Build_Local
     (Config   : Stabbypossum_Server_Config.Server_Config;
      User     : Stabbypossum_Storage.User;
      Object   : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   --  Materialize a local Announce as a distinct Mastodon status whose
   --  nested reblog is the already cached target.  The outer identity is the
   --  Announce activity, so Undo can tombstone the boost without hiding the
   --  original target status.
   function Build_Local_Reblog
     (Config   : Stabbypossum_Server_Config.Server_Config;
      User     : Stabbypossum_Storage.User;
      Announce : Stabbypossum_JSON.Value;
      Target   : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   --  A remote Announce as a status of its own: the booster's account,
   --  the boosted post's projection inside it as the reblog.  The outer
   --  identity is the Announce, so its Undo takes the boost out and
   --  leaves the post alone.
   function Build_Remote_Reblog
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Announce  : Stabbypossum_JSON.Value;
      Reblogged : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   function Build_Remote_Account
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Actor_ID : String) return Stabbypossum_JSON.Value;

   --  Materialized entries are viewer-neutral: "favourited"/"reblogged" are
   --  derived on read from the membership arrays maintained by counter
   --  deltas and the viewer's "@user@host" handle.  Nested "reblog" and
   --  "status" projections are overlaid too.
   procedure Overlay_Viewer
     (Projection    : in out Stabbypossum_JSON.Value;
      Viewer_Handle : String);

   --  Add viewer-dependent and relationship fields to an already constructed
   --  status without defining a second JSON shape.  Stabbypossum_MastoAPI uses
   --  this operation for point reads while local_delivery stores Build_Local.
   procedure Set_Runtime_Fields
     (Projection             : in out Stabbypossum_JSON.Value;
      Account                : Stabbypossum_JSON.Value;
      Media_Attachments      : Stabbypossum_JSON.Value;
      Mentions               : Stabbypossum_JSON.Value;
      Tags                   : Stabbypossum_JSON.Value;
      Emojis                 : Stabbypossum_JSON.Value;
      Reactions              : Stabbypossum_JSON.Value;
      Poll                   : Stabbypossum_JSON.Value;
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
     (Projection : Stabbypossum_JSON.Value) return String;

   --  The status Object quotes, under "quote" as Mastodon's API has it:
   --  the quoted post as the store holds it now, or a state saying why
   --  it is not shown.  Build_Local and Build_Remote already do this; a
   --  status built from Build_Base asks for it.
   function With_Quote
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Projection : Stabbypossum_JSON.Value;
      Object     : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

   --  The quote emptied when Reader blocked its author or its instance
   --  is blocked.  An empty Reader.UID checks the instance only.
   function Without_Blocked_Quote
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Reader     : Stabbypossum_Storage.User;
      Projection : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;

private

   --  A remote status reaches a timeline only through the child
   --  Stabbypossum_Status_Projection.Timeline, which reads the author first
   --  and names the communities: keeping these here makes any other path
   --  a compile error.

   --  The author of a status: attributedTo, the Person among several
   --  (PeerTube), or the activity's actor.
   function Actor_ID (Object : Stabbypossum_JSON.Value) return String;

   --  Viewer-neutral projection of a cached remote status; no network I/O.
   --  An author missing from storage shows as the last segment of its URL.
   function Build_Remote
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Object   : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value;
end Stabbypossum_Status_Projection;
