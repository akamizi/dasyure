with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Unbounded;

with Stabbypossum_Maildir_Names;

--  One timeline is one Maildir:
--
--    <root>/tmp/            a copy being written
--    <root>/new/0001/ ...   delivered copies
--    <root>/cur/0001/ ...   seen copies (cleared notifications)
--    <root>/gone/0001/ ...  tombstones
--
--  Each numbered folder holds at most Bucket_Size files; a new copy goes
--  to the lowest-numbered one with room.  The state of a copy is the
--  folder it is in, everything else is in its name.  No file here is
--  written by more than one job, and none holds state about another.
package Stabbypossum_Maildir is

   type Copy_State is (New_State, Cur_State, Gone_State);

   Bucket_Size : constant := 1_000;

   type Copy is record
      State  : Copy_State := New_State;
      Bucket : Ada.Strings.Unbounded.Unbounded_String;
      File   : Ada.Strings.Unbounded.Unbounded_String;
      Name   : Stabbypossum_Maildir_Names.Copy_Name;
   end record;

   package Copy_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => Copy);

   type Listing is record
      Copies   : Copy_Vectors.Vector;
      --  Per state, the bucket a new copy goes to.
      Free_New, Free_Cur, Free_Gone : Ada.Strings.Unbounded.Unbounded_String;
      Complete : Boolean := False;
   end record;

   function State_Folder (State : Copy_State) return String;

   --  Every copy under Root (Storage_Root is the allowed root for the
   --  filesystem layer).  Names that are not copies are left out.  A
   --  missing Root is an empty, complete listing.
   function Read
     (Storage_Root, Root : String;
      Include_Gone       : Boolean := True) return Listing;

   function Path (Root : String; Item : Copy) return String;

   function Free_Bucket (List : Listing; State : Copy_State) return String;

   --  Write Content as a new copy named Name into State, through tmp/.
   --  A copy already under that exact name is the same version: success.
   function Place
     (Storage_Root, Root : String;
      State              : Copy_State;
      Bucket             : String;
      Name               : Stabbypossum_Maildir_Names.Copy_Name;
      Content            : String) return Boolean;

   --  Remove one copy; one already gone is success.
   function Remove (Storage_Root, Root : String; Item : Copy) return Boolean;

   --  Rename one copy into To_State, in the folder of the same number.
   function Move
     (Storage_Root, Root : String;
      Item               : Copy;
      To_State           : Copy_State) return Boolean;

   --  The bytes of one copy; Found is False when it is not there.
   function Content
     (Storage_Root, Root : String;
      Item               : Copy;
      Found              : out Boolean) return String;

   --  Remove what an interrupted write left in tmp/.
   procedure Clean_Tmp (Storage_Root, Root : String);

end Stabbypossum_Maildir;
