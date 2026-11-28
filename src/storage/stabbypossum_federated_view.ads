private with Ada.Calendar;
private with Ada.Containers.Indefinite_Ordered_Maps;
private with Ada.Containers.Indefinite_Vectors;
private with Ada.Strings.Unbounded;

with Stabbypossum_JSON;
with Stabbypossum_Server_Config;

--  The federated timeline as one user sees it (doc/block-rules.md): the
--  same entries for everybody, with a mark on those by an account the
--  reader has on None, or boosted by one.  The marks are worked out by
--  one background worker for the active users, and kept on disk, one
--  empty file per marked entry, in user/<uid>/federated-view/; reading
--  only asks whether the file is there.
package Stabbypossum_Federated_View is

   --  A user is active from a request until this long without one.
   Active_For : constant Duration := 30.0 * 60.0;

   --  Seconds between two passes of the worker.
   Every : constant Duration := 15.0;

   --  A request of UID, web or app.
   procedure Touch (UID : String);

   --  UID logged out of the web UI: no longer active.
   procedure Forget (UID : String);

   --  Item, an entry of the federated timeline as it is served, is
   --  marked for UID.
   function Marked
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      Item   : Stabbypossum_JSON.Value) return Boolean;

   --  What the worker knows of the views, its own: after a restart
   --  nothing is known, and each view is built again.
   type Views is limited private;

   --  One pass of the worker: the active users' views brought up to the
   --  federated timeline, rebuilt for those whose rows changed.
   procedure Update
     (Config : Stabbypossum_Server_Config.Server_Config;
      Known  : in out Views);

private

   package Key_Vectors is new Ada.Containers.Indefinite_Vectors
     (Positive, String);

   type View_State is record
      Built   : Boolean := False;
      Stamp   : Ada.Calendar.Time := Ada.Calendar.Time_Of (1970, 1, 1);
      Newest  : Ada.Strings.Unbounded.Unbounded_String;
      Seen    : Key_Vectors.Vector;   --  newest first
      Walking : Boolean := False;
      Broken  : Boolean := False;     --  a mark not written this pass
      --  Built once more at the next pass: a change in the same second
      --  as this build would not move the folder's time.
      Recheck : Boolean := False;
      Found   : Key_Vectors.Vector;   --  this pass, newest first
   end record;

   package State_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (String, View_State);

   type Views is limited record
      States : State_Maps.Map;
   end record;

end Stabbypossum_Federated_View;
