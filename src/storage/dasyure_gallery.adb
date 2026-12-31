with Interfaces;

with GNAT.MD5;

with Dasyure_FS;
with Dasyure_JSON;
with Dasyure_Log;

package body Dasyure_Gallery is

   Suffix : constant String := ".json";

   --  An entry is some 100 bytes and an id.
   Max_File : constant := 65_536;

   function Root_Of
     (Config : Dasyure_Server_Config.Server_Config) return String is
     (To_String (Config.Basedir));

   function Folder_Of
     (Config : Dasyure_Server_Config.Server_Config; UID : String)
      return String is
     (Root_Of (Config) & "/user/" & UID & "/gallery");

   function Path_Of
     (Config : Dasyure_Server_Config.Server_Config; UID, ID : String)
      return String is
     (Folder_Of (Config, UID) & "/" & GNAT.MD5.Digest (ID) & Suffix);

   function Is_MD5 (Text : String) return Boolean is
     (Text'Length = 32
      and then (for all C of Text => C in '0' .. '9' | 'a' .. 'f'));

   function Before (Left, Right : Item) return Boolean is
     (Left.Published > Right.Published
      or else (Left.Published = Right.Published
               and then Left.MD5 < Right.MD5));

   package Sorting is new Item_Vectors.Generic_Sorting ("<" => Before);

   procedure Read_Entry
     (Config : Dasyure_Server_Config.Server_Config;
      Path   : String;
      One    : out Item;
      Found  : out Boolean)
   is
      use type Dasyure_FS.Bounded_Read_Status;
      Text   : Unbounded_String;
      Status : Dasyure_FS.Bounded_Read_Status;
   begin
      One := (ID => <>, MD5 => (others => '0'), Published => 0);
      Found := False;
      Dasyure_FS.Read_Exact_File_Under
        (Root_Of (Config), Path, Max_File, Text, Status);
      if Status /= Dasyure_FS.Read_Succeeded then
         return;
      end if;
      declare
         Data : constant Dasyure_JSON.Value :=
           Dasyure_JSON.Read (To_String (Text));
         ID   : constant String := Dasyure_JSON.Get (Data, "id");
      begin
         One :=
           (ID        => To_Unbounded_String (ID),
            MD5       => GNAT.MD5.Digest (ID),
            Published => Dasyure_JSON.Get (Data, "published"));
         Found := ID /= "";
      end;
   exception
      when others =>
         Found := False;
   end Read_Entry;

   function Add
     (Config         : Dasyure_Server_Config.Server_Config;
      UID, ID        : String;
      Published, Now : Long_Long_Integer) return Boolean
   is
      Path  : constant String := Path_Of (Config, UID, ID);
      One   : Item;
      Found : Boolean;
      Data  : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
   begin
      if Contains (Config, UID, ID) then
         Read_Entry (Config, Path, One, Found);
         if Found then
            return True;
         end if;
      end if;
      Dasyure_JSON.Set_Field (Data, "id", ID);
      Dasyure_JSON.Set_Field
        (Data, "published",
         Dasyure_JSON.Create
           (Interfaces.Integer_64
              (if Published in 1 .. Now then Published else Now)));
      Dasyure_JSON.Set_Field
        (Data, "chosen", Dasyure_JSON.Create (Interfaces.Integer_64 (Now)));
      return Dasyure_FS.Write_Durable_Exact_Storage_File_Under
        (Root_Of (Config), Path, Dasyure_JSON.Write (Data));
   end Add;

   function Remove
     (Config  : Dasyure_Server_Config.Server_Config;
      UID, ID : String) return Boolean is
     (not Contains (Config, UID, ID)
      or else Dasyure_FS.Durable_Delete_Storage_File_Under
        (Root_Of (Config), Path_Of (Config, UID, ID)));

   function Contains
     (Config  : Dasyure_Server_Config.Server_Config;
      UID, ID : String) return Boolean is
     (UID /= "" and then ID /= ""
      and then Dasyure_FS.Exists_Under
        (Root_Of (Config), Path_Of (Config, UID, ID)));

   procedure List
     (Config   : Dasyure_Server_Config.Server_Config;
      UID      : String;
      Items    : out Item_Vectors.Vector;
      Complete : out Boolean)
   is
      use type Dasyure_FS.Path_Probe_Status;
      Folder : constant String := Folder_Of (Config, UID);

      procedure Take (Name : String) is
         One   : Item;
         Found : Boolean;
      begin
         --  Not a file being written, nor anything put there by hand.
         if Name'Length /= 32 + Suffix'Length
           or else not Is_MD5 (Name (Name'First .. Name'First + 31))
           or else Name (Name'First + 32 .. Name'Last) /= Suffix
         then
            return;
         end if;
         Read_Entry (Config, Folder & "/" & Name, One, Found);
         if Found and then Name (Name'First .. Name'First + 31) = One.MD5
         then
            Items.Append (One);
         else
            Dasyure_Log.Error_XULF
              (Context => "gallery",
               Event   => "entry-not-read",
               Reason  => "damaged-or-unreadable",
               File    => "src/storage/dasyure_gallery.adb",
               Line    => 1,
               Site    => "xulf-95b31328-d6ec-498e-87fa-35e17cdcf6b5",
               Extra   =>
                 Dasyure_Log.Field ("uid", UID)
                 & Dasyure_Log.Field ("name", Name)
                 & Dasyure_Log.Field ("retry", "next-read"),
               Required_Fields => "uid,name,retry");
         end if;
      end Take;
   begin
      Items.Clear;
      if Dasyure_FS.Probe_Path_Under (Root_Of (Config), Folder)
        = Dasyure_FS.Probe_Missing
      then
         Complete := True;
         return;
      end if;
      Complete := Dasyure_FS.Scan_Names_Under (Folder, Take'Access);
      Sorting.Sort (Items);
   end List;

   function Cursor_Of (One : Item) return String is
      Image : constant String := One.Published'Image;
   begin
      return
        (if One.Published < 0 then Image
         else Image (Image'First + 1 .. Image'Last)) & "-" & One.MD5;
   end Cursor_Of;

   function First_After
     (Items : Item_Vectors.Vector; Cursor : String) return Natural
   is
      Mark : Item := (ID => <>, MD5 => (others => '0'), Published => 0);
      Dash : constant Integer := Cursor'Last - 32;
   begin
      --  18 digits at most: they fit.
      if Cursor'Length not in 34 .. 51
        or else Cursor (Dash) /= '-'
        or else not Is_MD5 (Cursor (Dash + 1 .. Cursor'Last))
        or else (for some C of Cursor (Cursor'First .. Dash - 1) =>
                   C not in '0' .. '9')
      then
         return 0;
      end if;
      Mark.Published :=
        Long_Long_Integer'Value (Cursor (Cursor'First .. Dash - 1));
      Mark.MD5 := Cursor (Dash + 1 .. Cursor'Last);
      for I in 1 .. Items.Last_Index loop
         if Before (Mark, Items (I)) then
            return I;
         end if;
      end loop;
      return Items.Last_Index + 1;
   end First_After;
end Dasyure_Gallery;
