with Ada.Containers.Ordered_Maps;
with Ada.Containers.Ordered_Sets;
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

with Dasyure_Server_Config;

--  What each user has read in the forum view, in user/<uid>/forum.json:
--
--    {"since": n, "discussions":
--       [{"root": "<key>", "opened": n, "read": ["<key>", ...]}]}
--
--  Since is when the view was first used; root is the post a discussion
--  was opened on; read lists the replies shown.  Times are Unix times, and
--  a key is the first 16 digits of the md5 of a post's id.
package Dasyure_Forum_Marks is
   use Ada.Strings.Unbounded;

   package ID_Vectors is new Ada.Containers.Vectors
     (Positive, Unbounded_String);

   type Marks is private;

   --  A file that is missing or damaged reads as "never used".  So does one
   --  that cannot be read, but then Start and Mark leave it as it is.
   function Load
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Marks;

   --  Load, and the first time what is published from Now on is new.
   function Start
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Now    : Long_Long_Integer) return Marks;

   --  UID opened Root and was shown Shown.  Of what was read, only what is
   --  in Known, the replies the discussion has now, is kept.  Does nothing
   --  before the forum is first used.
   procedure Mark
     (Config       : Dasyure_Server_Config.Server_Config;
      UID, Root    : String;
      Shown, Known : ID_Vectors.Vector;
      Now          : Long_Long_Integer);

   --  0: the view was never used.
   function Since (Item : Marks) return Long_Long_Integer;
   function Is_Opened (Item : Marks; Root : String) return Boolean;
   --  In whichever discussion: when the post at its top arrives late, a
   --  discussion changes root, and what was read stays read.
   function Is_Read (Item : Marks; ID : String) return Boolean;

private
   subtype Key is String (1 .. 16);

   package Key_Sets is new Ada.Containers.Ordered_Sets (Key);

   type Opening is record
      Opened : Long_Long_Integer := 0;
      Read   : Key_Sets.Set;
   end record;

   package Opening_Maps is new Ada.Containers.Ordered_Maps (Key, Opening);

   type Marks is record
      Since       : Long_Long_Integer := 0;
      Discussions : Opening_Maps.Map;
      Read        : Key_Sets.Set;  --  of all of them
      Unreadable  : Boolean := False;
   end record;
end Dasyure_Forum_Marks;
