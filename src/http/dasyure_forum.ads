with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

with Dasyure_Forum_Marks;
with Dasyure_JSON;
with Dasyure_Server_Config;

--  A timeline grouped by discussion, for the forum view.  It knows neither
--  HTTP nor where the timeline is kept: the caller hands out the entries,
--  newest first, and says which posts the reader is shown.  A post that is
--  not shown is passed through and left out, as in a conversation.
package Dasyure_Forum is
   use Ada.Strings.Unbounded;

   type Entry_Item is record
      URI        : Unbounded_String;  --  the post, or the post boosted
      Boosted_By : Unbounded_String;  --  the booster's actor, "" for none
   end record;
   package Entry_Vectors is new Ada.Containers.Vectors (Positive, Entry_Item);

   type Discussion is record
      Lead       : Unbounded_String;  --  id of the post on the row
      Boosted_By : Unbounded_String;  --  when its newest entry boosts Lead
      Replies    : Natural := 0;      --  at most Max_Shown_Replies
      More       : Boolean := False;  --  there are more: "50+"
      New_Count  : Natural := 0;      --  at most Max_Shown_Replies
      Last_Reply : Unbounded_String;  --  "" when there is none
   end record;
   package Discussion_Vectors is new Ada.Containers.Vectors
     (Positive, Discussion);

   --  The topmost post the reader is shown, going up from ID; "" when
   --  there is none.
   function Lead_Of
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Shown  : not null access function
        (Object : Dasyure_JSON.Value) return Boolean) return String;

   --  The replies the reader is shown below Lead, the nearest first.
   function Replies_Of
     (Config : Dasyure_Server_Config.Server_Config;
      Lead   : String;
      Shown  : not null access function
        (Object : Dasyure_JSON.Value) return Boolean)
      return Dasyure_Forum_Marks.ID_Vectors.Vector;

   --  Whether ID, a reply in Lead's discussion, is new to Reader, an
   --  actor's id.
   function Is_New_Reply
     (Config           : Dasyure_Server_Config.Server_Config;
      Reader, Lead, ID : String;
      Marks            : Dasyure_Forum_Marks.Marks) return Boolean;

   --  A page: the discussions of the next entries, in the order of the
   --  newest entry of each.  Next hands out Limit entries at most, fewer
   --  when it leaves some out, and says whether others follow.  Answered:
   --  only those with a reply, and those Reader opened.
   procedure Collect
     (Config   : Dasyure_Server_Config.Server_Config;
      Reader   : String;
      Marks    : Dasyure_Forum_Marks.Marks;
      Shown    : not null access function
        (Object : Dasyure_JSON.Value) return Boolean;
      Next     : not null access procedure
        (Limit   : Positive;
         Entries : out Entry_Vectors.Vector;
         More    : out Boolean);
      Items    : out Discussion_Vectors.Vector;
      Has_More : out Boolean;
      Answered : Boolean := False);
end Dasyure_Forum;
