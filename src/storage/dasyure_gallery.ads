with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

with Dasyure_Server_Config;

--  The posts each user chose for their gallery, a file each in
--  user/<uid>/gallery/<md5 of the post's id>.json:
--
--    {"id": "<id>", "published": n, "chosen": n}
--
--  Never a copy of the post: what its author changes or deletes changes
--  or goes here too.  Times are Unix times.
package Dasyure_Gallery is
   use Ada.Strings.Unbounded;

   type Item is record
      ID        : Unbounded_String;
      MD5       : String (1 .. 32);
      Published : Long_Long_Integer;
   end record;

   package Item_Vectors is new Ada.Containers.Vectors (Positive, Item);

   --  Published is when the post came out; when that is not known (0) or
   --  has yet to come, Now stands in.  A post already chosen stays as it
   --  is.  False only when it could not be written.
   function Add
     (Config         : Dasyure_Server_Config.Server_Config;
      UID, ID        : String;
      Published, Now : Long_Long_Integer) return Boolean;

   --  True when it is not there afterwards, if it was before or not.
   function Remove
     (Config  : Dasyure_Server_Config.Server_Config;
      UID, ID : String) return Boolean;

   function Contains
     (Config  : Dasyure_Server_Config.Server_Config;
      UID, ID : String) return Boolean;

   --  The last published first, then by MD5.  A file that cannot be read
   --  as an entry is left out and left alone.  Complete is False when the
   --  folder could not be listed.
   procedure List
     (Config   : Dasyure_Server_Config.Server_Config;
      UID      : String;
      Items    : out Item_Vectors.Vector;
      Complete : out Boolean);

   --  Where a page ended.  It says a place in the order, not an entry, so
   --  it holds when that entry is removed.
   function Cursor_Of (One : Item) return String;

   --  The first of Items past Cursor; one more than the last when there is
   --  none, 0 when Cursor is not one.
   function First_After
     (Items : Item_Vectors.Vector; Cursor : String) return Natural;
end Dasyure_Gallery;
