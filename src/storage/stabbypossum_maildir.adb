with Ada.Directories;
with Ada.Strings.Fixed;

with Stabbypossum_FS;

package body Stabbypossum_Maildir is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_FS.Path_Probe_Status;
   use type Stabbypossum_FS.Bounded_Read_Status;

   Max_Copy_Bytes : constant := 2_097_152;

   function State_Folder (State : Copy_State) return String is
     (case State is
         when New_State  => "new",
         when Cur_State  => "cur",
         when Gone_State => "gone");

   function Valid_Bucket (Name : String) return Boolean is
     (Name'Length = 4 and then (for all C of Name => C in '0' .. '9')
      and then Name /= "0000");

   function Bucket_Image (Number : Positive) return String is
     (Ada.Strings.Fixed.Tail
        (Ada.Strings.Fixed.Trim (Positive'Image (Number), Ada.Strings.Both),
         4, '0'));

   function Read
     (Storage_Root, Root : String;
      Include_Gone       : Boolean := True) return Listing
   is
      Result : Listing;
      Failed : Boolean := False;

      procedure Read_State (State : Copy_State) is
         State_Root : constant String :=
           Ada.Directories.Compose (Root, State_Folder (State));
         --  Buckets 1 .. 9999 and how full each is: the free one is the
         --  lowest with room, else the one after the highest.
         Counts : array (1 .. 9_999) of Natural := [others => 0];
         Highest : Natural := 0;

         procedure Read_Bucket (Bucket : String) is
            Bucket_Root : constant String :=
              Ada.Directories.Compose (State_Root, Bucket);
            Number : constant Positive := Positive'Value (Bucket);

            procedure Take (File : String) is
               Name : constant Stabbypossum_Maildir_Names.Copy_Name :=
                 Stabbypossum_Maildir_Names.Parse (File);
            begin
               Counts (Number) := Counts (Number) + 1;
               if Name.Valid then
                  Result.Copies.Append
                    (Copy'(State  => State,
                           Bucket => To_Unbounded_String (Bucket),
                           File   => To_Unbounded_String (File),
                           Name   => Name));
               end if;
            end Take;
         begin
            Highest := Natural'Max (Highest, Number);
            if not Stabbypossum_FS.Scan_Names_Under (Bucket_Root, Take'Access)
            then
               Failed := True;
            end if;
         end Read_Bucket;

         procedure Take_Bucket (Name : String) is
         begin
            if Valid_Bucket (Name) then
               Read_Bucket (Name);
            end if;
         end Take_Bucket;

         Free : Natural := 0;
      begin
         case Stabbypossum_FS.Probe_Path_Under (Storage_Root, State_Root) is
            when Stabbypossum_FS.Probe_Missing =>
               null;
            when Stabbypossum_FS.Probe_Indeterminate =>
               Failed := True;
            when Stabbypossum_FS.Probe_Present =>
               if not Stabbypossum_FS.Scan_Names_Under
                 (State_Root, Take_Bucket'Access)
               then
                  Failed := True;
               end if;
         end case;
         for Number in 1 .. Highest loop
            if Counts (Number) < Bucket_Size then
               Free := Number;
               exit;
            end if;
         end loop;
         if Free = 0 then
            Free := Natural'Min (Highest + 1, Counts'Last);
         end if;
         case State is
            when New_State =>
               Result.Free_New := To_Unbounded_String (Bucket_Image (Free));
            when Cur_State =>
               Result.Free_Cur := To_Unbounded_String (Bucket_Image (Free));
            when Gone_State =>
               Result.Free_Gone := To_Unbounded_String (Bucket_Image (Free));
         end case;
      end Read_State;
   begin
      Read_State (New_State);
      Read_State (Cur_State);
      if Include_Gone then
         Read_State (Gone_State);
      end if;
      Result.Complete := not Failed;
      return Result;
   exception
      when others =>
         Result.Complete := False;
         return Result;
   end Read;

   function Path (Root : String; Item : Copy) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose
           (Ada.Directories.Compose (Root, State_Folder (Item.State)),
            To_String (Item.Bucket)),
         To_String (Item.File)));

   function Free_Bucket (List : Listing; State : Copy_State) return String is
     (To_String
        (case State is
            when New_State  => List.Free_New,
            when Cur_State  => List.Free_Cur,
            when Gone_State => List.Free_Gone));

   function Place
     (Storage_Root, Root : String;
      State              : Copy_State;
      Bucket             : String;
      Name               : Stabbypossum_Maildir_Names.Copy_Name;
      Content            : String) return Boolean
   is
      File   : constant String := Stabbypossum_Maildir_Names.Image (Name);
      Folder : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Root, State_Folder (State)), Bucket);
      Target : constant String := Ada.Directories.Compose (Folder, File);
      Tmp    : constant String :=
        Ada.Directories.Compose (Ada.Directories.Compose (Root, "tmp"), File);
   begin
      if not Valid_Bucket (Bucket) then
         return False;
      end if;
      case Stabbypossum_FS.Probe_Path_Under (Storage_Root, Target) is
         when Stabbypossum_FS.Probe_Present =>
            return True;
         when Stabbypossum_FS.Probe_Indeterminate =>
            return False;
         when Stabbypossum_FS.Probe_Missing =>
            null;
      end case;
      return Stabbypossum_FS.Durable_Create_Storage_Path_Under
          (Storage_Root, Folder)
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Storage_Root, Tmp, Content, Overwrite => True)
        and then Stabbypossum_FS.Durable_Rename_Storage_Under
          (Storage_Root, Tmp, Target);
   exception
      when others =>
         return False;
   end Place;

   function Remove (Storage_Root, Root : String; Item : Copy) return Boolean is
   begin
      return Stabbypossum_FS.Durable_Delete_Storage_File_Under
        (Storage_Root, Path (Root, Item));
   exception
      when others =>
         return False;
   end Remove;

   function Move
     (Storage_Root, Root : String;
      Item               : Copy;
      To_State           : Copy_State) return Boolean
   is
      Moved : Copy := Item;
   begin
      Moved.State := To_State;
      return Stabbypossum_FS.Durable_Create_Storage_Path_Under
          (Storage_Root, Ada.Directories.Containing_Directory (Path (Root, Moved)))
        and then Stabbypossum_FS.Durable_Rename_Storage_Under
          (Storage_Root, Path (Root, Item), Path (Root, Moved));
   exception
      when others =>
         return False;
   end Move;

   function Content
     (Storage_Root, Root : String;
      Item               : Copy;
      Found              : out Boolean) return String
   is
      Value  : Unbounded_String;
      Status : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Stabbypossum_FS.Read_Exact_File_Under
        (Storage_Root, Path (Root, Item), Max_Copy_Bytes, Value, Status);
      Found := Status = Stabbypossum_FS.Read_Succeeded;
      return (if Found then To_String (Value) else "");
   exception
      when others =>
         Found := False;
         return "";
   end Content;

   procedure Clean_Tmp (Storage_Root, Root : String) is
      Tmp_Root : constant String := Ada.Directories.Compose (Root, "tmp");

      procedure Drop (File : String) is
         Ignored : constant Boolean :=
           Stabbypossum_FS.Durable_Delete_Storage_File_Under
             (Storage_Root, Ada.Directories.Compose (Tmp_Root, File));
         pragma Unreferenced (Ignored);
      begin
         null;
      end Drop;
   begin
      if Stabbypossum_FS.Probe_Path_Under (Storage_Root, Tmp_Root) =
        Stabbypossum_FS.Probe_Present
      then
         declare
            Ignored : constant Boolean :=
              Stabbypossum_FS.Scan_Names_Under (Tmp_Root, Drop'Access);
            pragma Unreferenced (Ignored);
         begin
            null;
         end;
      end if;
   exception
      when others =>
         null;
   end Clean_Tmp;

end Stabbypossum_Maildir;
