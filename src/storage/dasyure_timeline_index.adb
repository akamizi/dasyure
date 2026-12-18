with Ada.Calendar;
with Ada.Containers;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;

with Interfaces;

with Dasyure_FS;
with Dasyure_Log;

package body Dasyure_Timeline_Index is
   use type Ada.Calendar.Time;
   use type Ada.Containers.Count_Type;
   use type Dasyure_FS.Path_Probe_Status;
   use type Maildir.Copy_State;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Unsigned_8;

   package Byte_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Natural,
      Element_Type => Interfaces.Unsigned_8);

   type Packed_Copy is record
      State  : Maildir.Copy_State := Maildir.New_State;
      Bucket : Unbounded_String := Null_Unbounded_String;
   end record;
   use type Packed_Copy;
   use type Maildir.Copy;

   package Packed_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Packed_Copy,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   package Copy_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Maildir.Copy,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   package Present_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Natural,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   package Bucket_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Natural,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   type Recent_Entry is record
      Arrival : Unbounded_String := Null_Unbounded_String;
      Copies  : Maildir.Copy_Vectors.Vector;
   end record;

   package Recent_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Recent_Entry,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   package Recent_Arrival_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (Key_Type     => String,
      Element_Type => String,
      "<"          => "<");

   type Bloom is record
      Bits : Byte_Vectors.Vector;
   end record;

   type State_Counts is array (Maildir.Copy_State) of Natural;

   type Timeline_State is record
      Storage_Root      : Unbounded_String := Null_Unbounded_String;
      Root              : Unbounded_String := Null_Unbounded_String;
      Last_Used         : Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1);
      Valid             : Boolean := False;
      Bloom_Expected    : Natural := 0;
      Bloom_Inserts     : Natural := 0;
      Entry_Bloom       : Bloom;
      Object_Bloom      : Bloom;
      Arrival_Bloom     : Bloom;
      Recent_By_Entry   : Recent_Maps.Map;
      Recent_By_Arrival : Recent_Arrival_Maps.Map;
      Recent_Copies     : Natural := 0;
      Buckets           : Bucket_Maps.Map;
      Highest           : State_Counts := [others => 0];
      Current_Copies    : Natural := 0;
      Removed_Lines     : Natural := 0;
   end record;

   type Timeline_State_Access is access Timeline_State;
   procedure Free is new Ada.Unchecked_Deallocation
     (Timeline_State, Timeline_State_Access);

   package Timeline_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Timeline_State_Access,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   function Cache_Key (Storage_Root, Root : String) return String is
     (Storage_Root & ASCII.NUL & Root);

   function Index_Path (Root : String) return String is
     (Ada.Directories.Compose (Root, "index"));
   function Clean_Path (Root : String) return String is
     (Ada.Directories.Compose (Root, "index.clean"));
   function New_Path (Root : String) return String is
     (Ada.Directories.Compose (Root, "index.new"));

   function Parse_State_Text
     (Text  : String;
      State : out Maildir.Copy_State) return Boolean
   is
   begin
      if Text = "new" then
         State := Maildir.New_State;
         return True;
      elsif Text = "cur" then
         State := Maildir.Cur_State;
         return True;
      elsif Text = "gone" then
         State := Maildir.Gone_State;
         return True;
      end if;
      State := Maildir.New_State;
      return False;
   end Parse_State_Text;

   function Valid_Bucket (Text : String) return Boolean is
     (Text'Length = 4
      and then (for all C of Text => C in '0' .. '9')
      and then Text /= "0000");

   function Bucket_Image (Number : Positive) return String is
     (Ada.Strings.Fixed.Tail
        (Ada.Strings.Fixed.Trim
           (Positive'Image (Number), Ada.Strings.Both),
         4, '0'));

   function Bucket_Key (State : Maildir.Copy_State; Bucket : String)
      return String is
     (Maildir.State_Folder (State) & ":" & Bucket);

   procedure Parse_Index_Line
     (Line   : String;
      Kind   : out Character;
      File   : out Unbounded_String;
      State  : out Maildir.Copy_State;
      Bucket : out Unbounded_String;
      Name   : out Names.Copy_Name;
      Valid  : out Boolean)
   is
      Last_Space : Natural := 0;
      Prev_Space : Natural := 0;
      Text       : constant String :=
        (if Line'Length > 0 and then Line (Line'Last) = ASCII.CR
         then Line (Line'First .. Line'Last - 1)
         else Line);
      File_S   : Unbounded_String;
      State_S  : Unbounded_String;
      Bucket_S : Unbounded_String;
   begin
      Kind := '?';
      File := Null_Unbounded_String;
      State := Maildir.New_State;
      Bucket := Null_Unbounded_String;
      Name := Names.Parse ("");
      Valid := False;
      if Text'Length < 3
        or else Text (Text'First + 1) /= ' '
        or else Text (Text'First) not in 'A' | 'S' | 'R'
      then
         return;
      end if;
      Kind := Text (Text'First);
      if Kind = 'R' then
         File_S := To_Unbounded_String
           (Text (Text'First + 2 .. Text'Last));
         Name := Names.Parse (To_String (File_S));
         File := File_S;
         Valid := Name.Valid;
         return;
      end if;
      for Index in reverse Text'Range loop
         if Text (Index) = ' ' then
            if Last_Space = 0 then
               Last_Space := Index;
            else
               Prev_Space := Index;
               exit;
            end if;
         end if;
      end loop;
      if Last_Space = 0 or else Prev_Space = 0
        or else Prev_Space <= Text'First + 2
        or else Last_Space <= Prev_Space + 1
        or else Last_Space >= Text'Last
      then
         return;
      end if;
      File_S := To_Unbounded_String
        (Text (Text'First + 2 .. Prev_Space - 1));
      State_S := To_Unbounded_String
        (Text (Prev_Space + 1 .. Last_Space - 1));
      Bucket_S := To_Unbounded_String
        (Text (Last_Space + 1 .. Text'Last));
      Name := Names.Parse (To_String (File_S));
      if not Name.Valid
        or else not Parse_State_Text (To_String (State_S), State)
        or else not Valid_Bucket (To_String (Bucket_S))
      then
         return;
      end if;
      File := File_S;
      Bucket := Bucket_S;
      Valid := True;
   end Parse_Index_Line;

   function Hash64 (Value : String) return Interfaces.Unsigned_64 is
      H     : Interfaces.Unsigned_64 := 16#cbf29ce484222325#;
      Prime : constant Interfaces.Unsigned_64 := 16#100000001b3#;
   begin
      for C of Value loop
         H := H xor Interfaces.Unsigned_64 (Character'Pos (C));
         H := H * Prime;
      end loop;
      return H;
   end Hash64;

   procedure Bloom_Init (B : in out Bloom; Expected : Natural) is
      Bits_Count : constant Natural := Natural'Max (64, Expected * 10);
      Bytes      : constant Natural := (Bits_Count + 7) / 8;
   begin
      B.Bits.Clear;
      for I in 1 .. Bytes loop
         B.Bits.Append (0);
      end loop;
   end Bloom_Init;

   procedure Bloom_Add (B : in out Bloom; Key : String) is
   begin
      if Key = "" or else B.Bits.Is_Empty then
         return;
      end if;
      declare
         Bits_Count : constant Natural := Natural (B.Bits.Length) * 8;
         H : constant Interfaces.Unsigned_64 := Hash64 (Key);
         Pos1 : constant Natural :=
           Natural (H mod Interfaces.Unsigned_64 (Bits_Count));
         Pos2 : constant Natural :=
           Natural ((H / 1_000_003 + 17)
                    mod Interfaces.Unsigned_64 (Bits_Count));
         procedure Set_Bit (Pos : Natural) is
            Byte_Index : constant Natural := Pos / 8;
            Mask : constant Interfaces.Unsigned_8 :=
              Interfaces.Shift_Left
                (Interfaces.Unsigned_8'(1), Pos mod 8);
         begin
            B.Bits.Replace_Element
              (Byte_Index, B.Bits (Byte_Index) or Mask);
         end Set_Bit;
      begin
         Set_Bit (Pos1);
         Set_Bit (Pos2);
      end;
   end Bloom_Add;

   function Bloom_Surely_Absent (B : Bloom; Key : String) return Boolean is
   begin
      if Key = "" or else B.Bits.Is_Empty then
         return False;
      end if;
      declare
         Bits_Count : constant Natural := Natural (B.Bits.Length) * 8;
         H : constant Interfaces.Unsigned_64 := Hash64 (Key);
         Pos1 : constant Natural :=
           Natural (H mod Interfaces.Unsigned_64 (Bits_Count));
         Pos2 : constant Natural :=
           Natural ((H / 1_000_003 + 17)
                    mod Interfaces.Unsigned_64 (Bits_Count));
         function Has_Bit (Pos : Natural) return Boolean is
            Mask : constant Interfaces.Unsigned_8 :=
              Interfaces.Shift_Left
                (Interfaces.Unsigned_8'(1), Pos mod 8);
         begin
            return (B.Bits (Pos / 8) and Mask) /= 0;
         end Has_Bit;
      begin
         return not Has_Bit (Pos1) or else not Has_Bit (Pos2);
      end;
   end Bloom_Surely_Absent;

   procedure Evict_Oldest_Recent (S : Timeline_State_Access) is
      Pos        : Recent_Arrival_Maps.Cursor;
      Old_Key    : Unbounded_String;
   begin
      if S.Recent_By_Arrival.Is_Empty then
         return;
      end if;
      Pos := S.Recent_By_Arrival.First;
      Old_Key := To_Unbounded_String (Recent_Arrival_Maps.Element (Pos));
      if S.Recent_By_Entry.Contains (To_String (Old_Key)) then
         declare
            E : constant Recent_Entry :=
              S.Recent_By_Entry.Element (To_String (Old_Key));
         begin
            S.Recent_Copies :=
              (if Natural (E.Copies.Length) > S.Recent_Copies
               then 0
               else S.Recent_Copies - Natural (E.Copies.Length));
         end;
         S.Recent_By_Entry.Delete (To_String (Old_Key));
      end if;
      S.Recent_By_Arrival.Delete (Pos);
   end Evict_Oldest_Recent;

   procedure Recent_Add_Copy
     (S : Timeline_State_Access;
      C : Maildir.Copy)
   is
      Key     : constant String := To_String (C.Name.Entry_MD5);
      Arrival : constant String := To_String (C.Name.Arrival);
      File_S  : constant String := To_String (C.File);
   begin
      if S.Recent_By_Entry.Contains (Key) then
         declare
            E       : Recent_Entry := S.Recent_By_Entry.Element (Key);
            Updated : Boolean := False;
         begin
            for Index in 1 .. Natural (E.Copies.Length) loop
               if To_String (E.Copies (Index).File) = File_S then
                  E.Copies.Replace_Element (Index, C);
                  Updated := True;
                  exit;
               end if;
            end loop;
            if not Updated then
               E.Copies.Append (C);
               S.Recent_Copies := S.Recent_Copies + 1;
            end if;
            S.Recent_By_Entry.Replace (Key, E);
         end;
      else
         if Natural (S.Recent_By_Entry.Length) >= Recent_Entries then
            declare
               Pos    : constant Recent_Arrival_Maps.Cursor :=
                 S.Recent_By_Arrival.First;
               Oldest : constant String :=
                 Recent_Arrival_Maps.Key (Pos);
            begin
               if Arrival <= Oldest then
                  return;
               end if;
            end;
            Evict_Oldest_Recent (S);
         end if;
         declare
            E : Recent_Entry;
         begin
            E.Arrival := To_Unbounded_String (Arrival);
            E.Copies.Append (C);
            S.Recent_By_Entry.Insert (Key, E);
            S.Recent_By_Arrival.Include (Arrival, Key);
            S.Recent_Copies := S.Recent_Copies + 1;
         end;
      end if;
   end Recent_Add_Copy;

   procedure Recent_Move_Copy
     (S        : Timeline_State_Access;
      Item     : Maildir.Copy;
      To_State : Maildir.Copy_State;
      Bucket   : String)
   is
      Key    : constant String := To_String (Item.Name.Entry_MD5);
      File_S : constant String := To_String (Item.File);
   begin
      if not S.Recent_By_Entry.Contains (Key) then
         return;
      end if;
      declare
         E : Recent_Entry := S.Recent_By_Entry.Element (Key);
      begin
         for Index in 1 .. Natural (E.Copies.Length) loop
            if To_String (E.Copies (Index).File) = File_S then
               E.Copies (Index).State := To_State;
               E.Copies (Index).Bucket := To_Unbounded_String (Bucket);
               S.Recent_By_Entry.Replace (Key, E);
               return;
            end if;
         end loop;
      end;
   end Recent_Move_Copy;

   procedure Recent_Remove_Copy
     (S    : Timeline_State_Access;
      Item : Maildir.Copy)
   is
      Key    : constant String := To_String (Item.Name.Entry_MD5);
      File_S : constant String := To_String (Item.File);
   begin
      if not S.Recent_By_Entry.Contains (Key) then
         return;
      end if;
      declare
         E     : Recent_Entry := S.Recent_By_Entry.Element (Key);
         Found : Boolean := False;
      begin
         if not E.Copies.Is_Empty then
            for Index in reverse 1 .. Natural (E.Copies.Length) loop
               if To_String (E.Copies (Index).File) = File_S then
                  E.Copies.Delete (Index);
                  Found := True;
               end if;
            end loop;
         end if;
         if Found then
            S.Recent_Copies :=
              (if S.Recent_Copies = 0 then 0 else S.Recent_Copies - 1);
         end if;
         if E.Copies.Is_Empty then
            S.Recent_By_Entry.Delete (Key);
            if S.Recent_By_Arrival.Contains (To_String (E.Arrival)) then
               S.Recent_By_Arrival.Delete (To_String (E.Arrival));
            end if;
         else
            S.Recent_By_Entry.Replace (Key, E);
         end if;
      end;
   end Recent_Remove_Copy;

   procedure Adjust_Bucket
     (S      : Timeline_State_Access;
      State  : Maildir.Copy_State;
      Bucket : String;
      Change : Integer)
   is
      Key     : constant String := Bucket_Key (State, Bucket);
      Current : Natural :=
        (if S.Buckets.Contains (Key) then S.Buckets.Element (Key) else 0);
   begin
      if Change >= 0 then
         Current := Current + Natural (Change);
      else
         Current :=
           (if Current > Natural (-Change)
            then Current - Natural (-Change)
            else 0);
      end if;
      if Current = 0 then
         if S.Buckets.Contains (Key) then
            S.Buckets.Delete (Key);
         end if;
      else
         S.Buckets.Include (Key, Current);
      end if;
      if Change > 0 and then Valid_Bucket (Bucket) then
         declare
            N : constant Natural := Natural'Value (Bucket);
         begin
            if N > S.Highest (State) then
               S.Highest (State) := N;
            end if;
         end;
      end if;
   end Adjust_Bucket;

   procedure Add_To_Blooms
     (S    : Timeline_State_Access;
      Name : Names.Copy_Name)
   is
   begin
      Bloom_Add (S.Entry_Bloom, To_String (Name.Entry_MD5));
      Bloom_Add (S.Object_Bloom, To_String (Name.Object_MD5));
      Bloom_Add (S.Arrival_Bloom, To_String (Name.Arrival));
   end Add_To_Blooms;

   function State_Bytes (S : Timeline_State_Access) return Natural is
   begin
      return 1_024
        + Natural (S.Entry_Bloom.Bits.Length)
        + Natural (S.Object_Bloom.Bits.Length)
        + Natural (S.Arrival_Bloom.Bits.Length)
        + Natural (S.Buckets.Length) * 64
        + Natural (S.Recent_By_Entry.Length) * 256
        + S.Recent_Copies * 128;
   end State_Bytes;

   function Remove_Clean_Marker
     (Storage_Root, Root : String) return Boolean
   is
      Path : constant String := Clean_Path (Root);
   begin
      case Dasyure_FS.Probe_Path_Under (Storage_Root, Path) is
         when Dasyure_FS.Probe_Missing =>
            return True;
         when Dasyure_FS.Probe_Indeterminate =>
            return False;
         when Dasyure_FS.Probe_Present =>
            return Dasyure_FS.Durable_Delete_Storage_File_Under
              (Storage_Root, Path);
      end case;
   exception
      when others =>
         return False;
   end Remove_Clean_Marker;

   function Write_Clean_Marker
     (Storage_Root, Root : String) return Boolean
   is
   begin
      return Dasyure_FS.Write_Durable_Exact_Storage_File_Under
        (Storage_Root, Clean_Path (Root), "1", Overwrite => True);
   end Write_Clean_Marker;

   function Checkpoint_State (S : Timeline_State_Access) return Boolean is
      Storage_Root : constant String := To_String (S.Storage_Root);
      Root         : constant String := To_String (S.Root);
   begin
      if not Dasyure_FS.Sync_Storage_File_Under
        (Storage_Root, Index_Path (Root))
      then
         return False;
      end if;
      return Write_Clean_Marker (Storage_Root, Root);
   end Checkpoint_State;

   procedure Load_Into
     (Storage_Root, Root : String;
      S                  : Timeline_State_Access;
      Success            : out Boolean)
   is
      All_Files   : Packed_Maps.Map;
      Header_Seen : Boolean := False;
      Failed      : Boolean := False;
      R_Count     : Natural := 0;
      S_Count     : Natural := 0;

      procedure Take_Line (Line : String; Continue : out Boolean) is
         Kind         : Character;
         File, Bucket : Unbounded_String;
         State        : Maildir.Copy_State;
         Name         : Names.Copy_Name;
         Valid        : Boolean;
      begin
         Continue := not Failed;
         if Failed then
            return;
         end if;
         if not Header_Seen then
            if Line = Header then
               Header_Seen := True;
            else
               Failed := True;
               Continue := False;
            end if;
            return;
         end if;
         if Line = Header then
            Failed := True;
            Continue := False;
            return;
         end if;
         Parse_Index_Line
           (Line, Kind, File, State, Bucket, Name, Valid);
         if not Valid then
            Failed := True;
            Continue := False;
            return;
         end if;
         case Kind is
            when 'A' =>
               All_Files.Include
                 (To_String (File), (State => State, Bucket => Bucket));
            when 'S' =>
               if not All_Files.Contains (To_String (File)) then
                  Failed := True;
                  Continue := False;
                  return;
               end if;
               All_Files.Include
                 (To_String (File), (State => State, Bucket => Bucket));
               S_Count := S_Count + 1;
            when 'R' =>
               if not All_Files.Contains (To_String (File)) then
                  Failed := True;
                  Continue := False;
                  return;
               end if;
               All_Files.Delete (To_String (File));
               R_Count := R_Count + 1;
            when others =>
               Failed := True;
               Continue := False;
         end case;
      end Take_Line;

      Scan_Complete : Boolean;
   begin
      Success := False;
      Dasyure_FS.For_Each_Line_Under
        (Storage_Root, Index_Path (Root), Take_Line'Access, Scan_Complete);
      if Failed or else not Scan_Complete or else not Header_Seen then
         return;
      end if;
      S.Storage_Root := To_Unbounded_String (Storage_Root);
      S.Root := To_Unbounded_String (Root);
      S.Current_Copies := Natural (All_Files.Length);
      S.Removed_Lines := S_Count + 2 * R_Count;
      S.Bloom_Expected := Natural'Max (64, S.Current_Copies);
      Bloom_Init (S.Entry_Bloom, S.Bloom_Expected);
      Bloom_Init (S.Object_Bloom, S.Bloom_Expected);
      Bloom_Init (S.Arrival_Bloom, S.Bloom_Expected);
      for Cursor in All_Files.Iterate loop
         declare
            File_S : constant String := Packed_Maps.Key (Cursor);
            Name   : constant Names.Copy_Name := Names.Parse (File_S);
            C      : Maildir.Copy;
         begin
            if not Name.Valid then
               Success := False;
               return;
            end if;
            Add_To_Blooms (S, Name);
            S.Bloom_Inserts := S.Bloom_Inserts + 1;
            C.State := Packed_Maps.Element (Cursor).State;
            C.Bucket := Packed_Maps.Element (Cursor).Bucket;
            C.File := To_Unbounded_String (File_S);
            C.Name := Name;
            Adjust_Bucket (S, C.State, To_String (C.Bucket), 1);
            Recent_Add_Copy (S, C);
         end;
      end loop;
      S.Valid := True;
      Success := True;
   exception
      when Error : others =>
         Dasyure_Log.Warn_XULF
           (Context => "timeline-index.load",
            Event   => "failed",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/storage/dasyure_timeline_index.adb",
            Line    => 0,
            Extra   => Dasyure_Log.Field ("root", Root),
            Required_Fields => "root");
         S.Valid := False;
         Success := False;
   end Load_Into;

   procedure Scan_Index_For_Copies
     (Storage_Root, Root   : String;
      Entry_MD5, Object_MD5 : String;
      Copies               : out Maildir.Copy_Vectors.Vector;
      Complete             : out Boolean)
   is
      Matches     : Copy_Maps.Map;
      Header_Seen : Boolean := False;
      Failed      : Boolean := False;

      procedure Take_Line (Line : String; Continue : out Boolean) is
         Kind         : Character;
         File, Bucket : Unbounded_String;
         State        : Maildir.Copy_State;
         Name         : Names.Copy_Name;
         Valid        : Boolean;
      begin
         Continue := not Failed;
         if Failed then
            return;
         end if;
         if not Header_Seen then
            if Line = Header then
               Header_Seen := True;
            else
               Failed := True;
               Continue := False;
            end if;
            return;
         end if;
         Parse_Index_Line
           (Line, Kind, File, State, Bucket, Name, Valid);
         if not Valid then
            Failed := True;
            Continue := False;
            return;
         end if;
         case Kind is
            when 'A' =>
               if (Entry_MD5 = ""
                   or else To_String (Name.Entry_MD5) = Entry_MD5)
                 and then
                   (Object_MD5 = ""
                    or else To_String (Name.Object_MD5) = Object_MD5)
               then
                  Matches.Include
                    (To_String (File),
                     (State  => State,
                      Bucket => Bucket,
                      File   => File,
                      Name   => Name));
               end if;
            when 'S' =>
               if Matches.Contains (To_String (File)) then
                  declare
                     C : Maildir.Copy := Matches.Element (To_String (File));
                  begin
                     C.State := State;
                     C.Bucket := Bucket;
                     Matches.Replace (To_String (File), C);
                  end;
               end if;
            when 'R' =>
               if Matches.Contains (To_String (File)) then
                  Matches.Delete (To_String (File));
               end if;
            when others =>
               Failed := True;
               Continue := False;
         end case;
      end Take_Line;

      Scan_Complete : Boolean;
   begin
      Copies.Clear;
      Complete := False;
      Dasyure_FS.For_Each_Line_Under
        (Storage_Root, Index_Path (Root), Take_Line'Access, Scan_Complete);
      Complete := not Failed and then Scan_Complete and then Header_Seen;
      if Complete then
         for Cursor in Matches.Iterate loop
            Copies.Append (Copy_Maps.Element (Cursor));
         end loop;
      end if;
   exception
      when others =>
         Complete := False;
   end Scan_Index_For_Copies;

   function Grow_Blooms
     (S : Timeline_State_Access) return Boolean
   is
      New_Entry, New_Object, New_Arrival : Bloom;
      Inserts      : Natural := 0;
      New_Expected : constant Natural :=
        Natural'Max (256, S.Bloom_Inserts * 2);
      Failed       : Boolean := False;
      Header_Seen  : Boolean := False;
      Storage_Root : constant String := To_String (S.Storage_Root);
      Root         : constant String := To_String (S.Root);

      procedure Take_Line (Line : String; Continue : out Boolean) is
         Kind         : Character;
         File, Bucket : Unbounded_String;
         State        : Maildir.Copy_State;
         Name         : Names.Copy_Name;
         Valid        : Boolean;
      begin
         Continue := not Failed;
         if Failed then
            return;
         end if;
         if not Header_Seen then
            if Line = Header then
               Header_Seen := True;
            else
               Failed := True;
            end if;
            return;
         end if;
         Parse_Index_Line
           (Line, Kind, File, State, Bucket, Name, Valid);
         if not Valid then
            Failed := True;
            Continue := False;
         elsif Kind = 'A' then
            Bloom_Add (New_Entry, To_String (Name.Entry_MD5));
            Bloom_Add (New_Object, To_String (Name.Object_MD5));
            Bloom_Add (New_Arrival, To_String (Name.Arrival));
            Inserts := Inserts + 1;
         end if;
      end Take_Line;

      Scan_Complete : Boolean;
   begin
      Bloom_Init (New_Entry, New_Expected);
      Bloom_Init (New_Object, New_Expected);
      Bloom_Init (New_Arrival, New_Expected);
      Dasyure_FS.For_Each_Line_Under
        (Storage_Root, Index_Path (Root), Take_Line'Access, Scan_Complete);
      if Failed or else not Scan_Complete or else not Header_Seen then
         return False;
      end if;
      S.Entry_Bloom := New_Entry;
      S.Object_Bloom := New_Object;
      S.Arrival_Bloom := New_Arrival;
      S.Bloom_Expected := New_Expected;
      S.Bloom_Inserts := Inserts;
      return True;
   exception
      when others =>
         return False;
   end Grow_Blooms;

   function Compact_State
     (S : Timeline_State_Access) return Boolean
   is
      Storage_Root : constant String := To_String (S.Storage_Root);
      Root         : constant String := To_String (S.Root);
      All_Files    : Packed_Maps.Map;
      Header_Seen  : Boolean := False;
      Failed       : Boolean := False;

      procedure Take_Line (Line : String; Continue : out Boolean) is
         Kind         : Character;
         File, Bucket : Unbounded_String;
         State        : Maildir.Copy_State;
         Name         : Names.Copy_Name;
         Valid        : Boolean;
      begin
         Continue := not Failed;
         if Failed then
            return;
         end if;
         if not Header_Seen then
            if Line = Header then
               Header_Seen := True;
            else
               Failed := True;
            end if;
            return;
         end if;
         Parse_Index_Line
           (Line, Kind, File, State, Bucket, Name, Valid);
         if not Valid then
            Failed := True;
            Continue := False;
            return;
         end if;
         case Kind is
            when 'A' =>
               All_Files.Include
                 (To_String (File), (State => State, Bucket => Bucket));
            when 'S' =>
               if not All_Files.Contains (To_String (File)) then
                  Failed := True;
                  Continue := False;
               else
                  All_Files.Include
                    (To_String (File), (State => State, Bucket => Bucket));
               end if;
            when 'R' =>
               if All_Files.Contains (To_String (File)) then
                  All_Files.Delete (To_String (File));
               end if;
            when others =>
               Failed := True;
               Continue := False;
         end case;
      end Take_Line;

      Scan_Complete : Boolean;
      Text : Unbounded_String := To_Unbounded_String (Header & ASCII.LF);
   begin
      Dasyure_FS.For_Each_Line_Under
        (Storage_Root, Index_Path (Root), Take_Line'Access, Scan_Complete);
      if Failed or else not Scan_Complete or else not Header_Seen then
         return False;
      end if;
      for Cursor in All_Files.Iterate loop
         Ada.Strings.Unbounded.Append
           (Text,
            "A " & Packed_Maps.Key (Cursor) & " "
            & Maildir.State_Folder (Packed_Maps.Element (Cursor).State)
            & " " & To_String (Packed_Maps.Element (Cursor).Bucket)
            & ASCII.LF);
      end loop;
      if not Dasyure_FS.Write_Durable_Exact_Storage_File_Under
        (Storage_Root, New_Path (Root), To_String (Text), Overwrite => True)
      then
         return False;
      end if;
      if not Dasyure_FS.Durable_Replace_Storage_File_Under
        (Storage_Root, New_Path (Root), Index_Path (Root))
      then
         return False;
      end if;
      if not Write_Clean_Marker (Storage_Root, Root) then
         return False;
      end if;
      S.Removed_Lines := 0;
      return True;
   exception
      when others =>
         return False;
   end Compact_State;

   procedure Write_Rebuilt_Index
     (Storage_Root, Root : String;
      S                  : Timeline_State_Access;
      List               : Maildir.Listing;
      Success            : out Boolean)
   is
      Text : Unbounded_String := To_Unbounded_String (Header & ASCII.LF);
   begin
      Success := False;
      if not List.Complete then
         return;
      end if;
      if not Dasyure_FS.Durable_Create_Storage_Path_Under
        (Storage_Root, Root)
      then
         return;
      end if;
      if not Remove_Clean_Marker (Storage_Root, Root) then
         return;
      end if;
      S.Storage_Root := To_Unbounded_String (Storage_Root);
      S.Root := To_Unbounded_String (Root);
      S.Valid := True;
      S.Current_Copies := 0;
      S.Removed_Lines := 0;
      S.Bloom_Expected := Natural'Max (64, Natural (List.Copies.Length));
      Bloom_Init (S.Entry_Bloom, S.Bloom_Expected);
      Bloom_Init (S.Object_Bloom, S.Bloom_Expected);
      Bloom_Init (S.Arrival_Bloom, S.Bloom_Expected);
      for C of List.Copies loop
         if C.Name.Valid then
            declare
               File_S : constant String := To_String (C.File);
            begin
               Append
                 (Text,
                  "A " & File_S & " "
                  & Maildir.State_Folder (C.State) & " "
                  & To_String (C.Bucket) & ASCII.LF);
               Add_To_Blooms (S, C.Name);
               S.Bloom_Inserts := S.Bloom_Inserts + 1;
               Adjust_Bucket (S, C.State, To_String (C.Bucket), 1);
               Recent_Add_Copy (S, C);
               S.Current_Copies := S.Current_Copies + 1;
            end;
         end if;
      end loop;
      if not Dasyure_FS.Write_Durable_Exact_Storage_File_Under
        (Storage_Root, New_Path (Root), To_String (Text), Overwrite => True)
      then
         return;
      end if;
      if not Dasyure_FS.Durable_Replace_Storage_File_Under
        (Storage_Root, New_Path (Root), Index_Path (Root))
      then
         return;
      end if;
      if not Write_Clean_Marker (Storage_Root, Root) then
         return;
      end if;
      Success := True;
   exception
      when others =>
         Success := False;
   end Write_Rebuilt_Index;

   protected type Cache_Type is
      procedure Prepare
        (Storage_Root, Root : String;
         Status : out Prepare_Status);
      procedure Rebuild
        (Storage_Root, Root : String;
         List : Maildir.Listing;
         Success : out Boolean);
      procedure Begin_Mutation
        (Storage_Root, Root : String;
         Success : out Boolean);
      procedure Record_Place
        (Storage_Root, Root : String;
         State : Maildir.Copy_State;
         Bucket : String;
         Name : Names.Copy_Name;
         Success : out Boolean);
      procedure Record_Move
        (Storage_Root, Root : String;
         Item : Maildir.Copy;
         To_State : Maildir.Copy_State;
         Bucket : String;
         Success : out Boolean);
      procedure Record_Remove
        (Storage_Root, Root : String;
         Item : Maildir.Copy;
         Success : out Boolean);
      procedure Finish_Mutation
        (Storage_Root, Root : String;
         Success : out Boolean);
      procedure Find_Copies
        (Storage_Root, Root : String;
         Entry_MD5, Object_MD5 : String;
         Copies : out Maildir.Copy_Vectors.Vector;
         Complete : out Boolean);
      procedure Arrival_Exists
        (Storage_Root, Root : String;
         Arrival : String;
         Exists, Complete : out Boolean);
      procedure Next_Bucket
        (Storage_Root, Root : String;
         State : Maildir.Copy_State;
         Bucket : out Unbounded_String;
         Complete : out Boolean);
      procedure Checkpoint_All;
      procedure Forget (Storage_Root, Root : String);
      procedure Forget_Owner (Storage_Root : String);
      procedure Forget_All;
      procedure Set_Cap (Bytes : Natural);
      function Bytes return Natural;
      function Count return Natural;
      function Read_Count return Natural;
   private
      Timelines   : Timeline_Maps.Map;
      Total_Bytes : Natural := 0;
      Cap         : Natural := Default_Memory_Cap;
      Reads       : Natural := 0;

      procedure Touch (S : Timeline_State_Access);
      procedure Add_State (Key : String; S : Timeline_State_Access);
      procedure Drop_State (Key : String);
      procedure Evict_Idle;
      procedure Enforce_Cap (Keep : String; Protect : Boolean);
   end Cache_Type;

   protected body Cache_Type is
      procedure Touch (S : Timeline_State_Access) is
      begin
         S.Last_Used := Ada.Calendar.Clock;
      end Touch;

      procedure Add_State (Key : String; S : Timeline_State_Access) is
      begin
         Touch (S);
         if Timelines.Contains (Key) then
            declare
               Old : Timeline_State_Access := Timelines.Element (Key);
            begin
               Total_Bytes :=
                 (if State_Bytes (Old) > Total_Bytes
                  then 0
                  else Total_Bytes - State_Bytes (Old));
               Free (Old);
            end;
         end if;
         Timelines.Include (Key, S);
         Total_Bytes := Total_Bytes + State_Bytes (S);
      end Add_State;

      procedure Drop_State (Key : String) is
      begin
         if Timelines.Contains (Key) then
            declare
               S : Timeline_State_Access := Timelines.Element (Key);
            begin
               Total_Bytes :=
                 (if State_Bytes (S) > Total_Bytes
                  then 0
                  else Total_Bytes - State_Bytes (S));
               Timelines.Delete (Key);
               Free (S);
            end;
         end if;
      end Drop_State;

      procedure Evict_Idle is
         Now    : constant Ada.Calendar.Time := Ada.Calendar.Clock;
         Found  : Boolean := True;
         Victim : Unbounded_String;
      begin
         while Found and then not Timelines.Is_Empty loop
            Found := False;
            for Cursor in Timelines.Iterate loop
               declare
                  S : constant Timeline_State_Access :=
                    Timeline_Maps.Element (Cursor);
               begin
                  if S.Last_Used + Idle_Seconds < Now then
                     Found := True;
                     Victim := To_Unbounded_String
                       (Timeline_Maps.Key (Cursor));
                     exit;
                  end if;
               end;
            end loop;
            exit when not Found;
            declare
               Key : constant String := To_String (Victim);
               S   : constant Timeline_State_Access :=
                 Timelines.Element (Key);
               Ignored : constant Boolean := Checkpoint_State (S);
               pragma Unreferenced (Ignored);
            begin
               Drop_State (Key);
            end;
         end loop;
      end Evict_Idle;

      procedure Enforce_Cap (Keep : String; Protect : Boolean) is
         Found       : Boolean;
         Oldest_Key  : Unbounded_String;
         Oldest_Time : Ada.Calendar.Time := Ada.Calendar.Time_Of (1970, 1, 1);
      begin
         loop
            if Total_Bytes <= Cap then
               return;
            end if;
            if Protect and then Natural (Timelines.Length) <= 1 then
               return;
            end if;
            exit when Timelines.Is_Empty;
            Found := False;
            for Cursor in Timelines.Iterate loop
               declare
                  Key : constant String := Timeline_Maps.Key (Cursor);
               begin
                  if not Protect or else Key /= Keep then
                     declare
                        S : constant Timeline_State_Access :=
                          Timeline_Maps.Element (Cursor);
                     begin
                        if not Found or else S.Last_Used < Oldest_Time then
                           Found := True;
                           Oldest_Key := To_Unbounded_String (Key);
                           Oldest_Time := S.Last_Used;
                        end if;
                     end;
                  end if;
               end;
            end loop;
            exit when not Found;
            declare
               Key : constant String := To_String (Oldest_Key);
               S   : constant Timeline_State_Access :=
                 Timelines.Element (Key);
               Ignored : constant Boolean := Checkpoint_State (S);
               pragma Unreferenced (Ignored);
            begin
               Drop_State (Key);
            end;
         end loop;
      end Enforce_Cap;

      procedure Prepare
        (Storage_Root, Root : String;
         Status : out Prepare_Status)
      is
         Key         : constant String := Cache_Key (Storage_Root, Root);
         Index_Probe : Dasyure_FS.Path_Probe_Status;
         Clean_Probe : Dasyure_FS.Path_Probe_Status;
      begin
         Status := Prepare_IO_Error;
         Evict_Idle;
         if Timelines.Contains (Key) then
            Touch (Timelines.Element (Key));
            Enforce_Cap (Key, True);
            Status := Prepare_Ready;
            return;
         end if;
         Index_Probe := Dasyure_FS.Probe_Path_Under
           (Storage_Root, Index_Path (Root));
         Clean_Probe := Dasyure_FS.Probe_Path_Under
           (Storage_Root, Clean_Path (Root));
         if Index_Probe = Dasyure_FS.Probe_Indeterminate
           or else Clean_Probe = Dasyure_FS.Probe_Indeterminate
         then
            Status := Prepare_IO_Error;
         elsif Index_Probe = Dasyure_FS.Probe_Present
           and then Clean_Probe = Dasyure_FS.Probe_Present
         then
            declare
               S      : Timeline_State_Access := new Timeline_State;
               Loaded : Boolean;
            begin
               Touch (S);
               Reads := (if Reads = Natural'Last then 0 else Reads + 1);
               Load_Into (Storage_Root, Root, S, Loaded);
               if Loaded then
                  Add_State (Key, S);
                  Enforce_Cap (Key, True);
                  Status := Prepare_Ready;
               else
                  Free (S);
                  declare
                     Ignored : constant Boolean :=
                       Remove_Clean_Marker (Storage_Root, Root);
                     pragma Unreferenced (Ignored);
                  begin
                     Status := Prepare_Needs_Rebuild;
                  end;
               end if;
            end;
         else
            Status := Prepare_Needs_Rebuild;
         end if;
      exception
         when others =>
            Status := Prepare_IO_Error;
      end Prepare;

      procedure Rebuild
        (Storage_Root, Root : String;
         List : Maildir.Listing;
         Success : out Boolean)
      is
         Key : constant String := Cache_Key (Storage_Root, Root);
         S   : Timeline_State_Access := new Timeline_State;
      begin
         Write_Rebuilt_Index (Storage_Root, Root, S, List, Success);
         if Success then
            Add_State (Key, S);
            Enforce_Cap (Key, True);
         else
            Free (S);
         end if;
      exception
         when others =>
            Free (S);
            Success := False;
      end Rebuild;

      procedure Begin_Mutation
        (Storage_Root, Root : String;
         Success : out Boolean)
      is
      begin
         Success := Remove_Clean_Marker (Storage_Root, Root);
      exception
         when others =>
            Success := False;
      end Begin_Mutation;

      procedure Record_Place
        (Storage_Root, Root : String;
         State : Maildir.Copy_State;
         Bucket : String;
         Name : Names.Copy_Name;
         Success : out Boolean)
      is
         Key    : constant String := Cache_Key (Storage_Root, Root);
         File_S : constant String := Names.Image (Name);
      begin
         Success := False;
         if not Timelines.Contains (Key) or else not Name.Valid then
            return;
         end if;
         declare
            S         : constant Timeline_State_Access :=
              Timelines.Element (Key);
            Old_Bytes : constant Natural := State_Bytes (S);
         begin
            if not Dasyure_FS.Append_Storage_Line_Under
              (Storage_Root, Index_Path (Root),
               "A " & File_S & " " & Maildir.State_Folder (State)
               & " " & Bucket)
            then
               Drop_State (Key);
               return;
            end if;
            Adjust_Bucket (S, State, Bucket, 1);
            declare
               C : constant Maildir.Copy :=
                 (State  => State,
                  Bucket => To_Unbounded_String (Bucket),
                  File   => To_Unbounded_String (File_S),
                  Name   => Name);
            begin
               Recent_Add_Copy (S, C);
            end;
            S.Current_Copies := S.Current_Copies + 1;
            if S.Bloom_Expected > 0
              and then S.Bloom_Inserts >= S.Bloom_Expected * 2
            then
               Reads := (if Reads = Natural'Last then 0 else Reads + 1);
               if not Grow_Blooms (S) then
                  Add_To_Blooms (S, Name);
                  S.Bloom_Inserts := S.Bloom_Inserts + 1;
                  S.Bloom_Expected := S.Bloom_Inserts * 2;
               end if;
            else
               Add_To_Blooms (S, Name);
               S.Bloom_Inserts := S.Bloom_Inserts + 1;
            end if;
            Touch (S);
            Total_Bytes :=
              (if Old_Bytes > Total_Bytes then 0
               else Total_Bytes - Old_Bytes) + State_Bytes (S);
            Enforce_Cap (Key, True);
            Success := True;
         end;
      exception
         when others =>
            Drop_State (Key);
            Success := False;
      end Record_Place;

      procedure Record_Move
        (Storage_Root, Root : String;
         Item : Maildir.Copy;
         To_State : Maildir.Copy_State;
         Bucket : String;
         Success : out Boolean)
      is
         Key : constant String := Cache_Key (Storage_Root, Root);
      begin
         Success := False;
         if not Timelines.Contains (Key) then
            return;
         end if;
         declare
            S         : constant Timeline_State_Access :=
              Timelines.Element (Key);
            Old_Bytes : constant Natural := State_Bytes (S);
         begin
            if not Dasyure_FS.Append_Storage_Line_Under
              (Storage_Root, Index_Path (Root),
               "S " & To_String (Item.File) & " "
               & Maildir.State_Folder (To_State) & " " & Bucket)
            then
               Drop_State (Key);
               return;
            end if;
            Adjust_Bucket (S, Item.State, To_String (Item.Bucket), -1);
            Adjust_Bucket (S, To_State, Bucket, 1);
            Recent_Move_Copy (S, Item, To_State, Bucket);
            S.Removed_Lines := S.Removed_Lines + 1;
            Touch (S);
            Total_Bytes :=
              (if Old_Bytes > Total_Bytes then 0
               else Total_Bytes - Old_Bytes) + State_Bytes (S);
            Success := True;
         end;
      exception
         when others =>
            Drop_State (Key);
            Success := False;
      end Record_Move;

      procedure Record_Remove
        (Storage_Root, Root : String;
         Item : Maildir.Copy;
         Success : out Boolean)
      is
         Key : constant String := Cache_Key (Storage_Root, Root);
      begin
         Success := False;
         if not Timelines.Contains (Key) then
            return;
         end if;
         declare
            S         : constant Timeline_State_Access :=
              Timelines.Element (Key);
            Old_Bytes : constant Natural := State_Bytes (S);
         begin
            if not Dasyure_FS.Append_Storage_Line_Under
              (Storage_Root, Index_Path (Root),
               "R " & To_String (Item.File))
            then
               Drop_State (Key);
               return;
            end if;
            Adjust_Bucket (S, Item.State, To_String (Item.Bucket), -1);
            Recent_Remove_Copy (S, Item);
            S.Current_Copies :=
              (if S.Current_Copies = 0 then 0 else S.Current_Copies - 1);
            S.Removed_Lines := S.Removed_Lines + 2;
            Touch (S);
            Total_Bytes :=
              (if Old_Bytes > Total_Bytes then 0
               else Total_Bytes - Old_Bytes) + State_Bytes (S);
            Success := True;
         end;
      exception
         when others =>
            Drop_State (Key);
            Success := False;
      end Record_Remove;

      procedure Finish_Mutation
        (Storage_Root, Root : String;
         Success : out Boolean)
      is
         Key : constant String := Cache_Key (Storage_Root, Root);
      begin
         Success := False;
         if not Timelines.Contains (Key) then
            return;
         end if;
         declare
            S : constant Timeline_State_Access := Timelines.Element (Key);
         begin
            if S.Removed_Lines > S.Current_Copies / 2 then
               Reads := (if Reads = Natural'Last then 0 else Reads + 1);
               Success := Compact_State (S);
            else
               Success := True;
            end if;
         end;
      exception
         when others =>
            Success := False;
      end Finish_Mutation;

      procedure Find_Copies
        (Storage_Root, Root : String;
         Entry_MD5, Object_MD5 : String;
         Copies : out Maildir.Copy_Vectors.Vector;
         Complete : out Boolean)
      is
         Key : constant String := Cache_Key (Storage_Root, Root);
      begin
         Copies.Clear;
         Complete := False;
         if not Timelines.Contains (Key) then
            return;
         end if;
         declare
            S : constant Timeline_State_Access := Timelines.Element (Key);
         begin
            Touch (S);
            if Entry_MD5 /= "" then
               if Bloom_Surely_Absent (S.Entry_Bloom, Entry_MD5) then
                  Complete := True;
                  return;
               end if;
               if S.Recent_By_Entry.Contains (Entry_MD5) then
                  Copies := S.Recent_By_Entry.Element (Entry_MD5).Copies;
                  Complete := True;
                  return;
               end if;
               Reads := (if Reads = Natural'Last then 0 else Reads + 1);
               Scan_Index_For_Copies
                 (Storage_Root, Root, Entry_MD5, "", Copies, Complete);
            elsif Object_MD5 /= "" then
               if Bloom_Surely_Absent (S.Object_Bloom, Object_MD5) then
                  Complete := True;
                  return;
               end if;
               Reads := (if Reads = Natural'Last then 0 else Reads + 1);
               Scan_Index_For_Copies
                 (Storage_Root, Root, "", Object_MD5, Copies, Complete);
            else
               Complete := True;
            end if;
         end;
      exception
         when others =>
            Copies.Clear;
            Complete := False;
      end Find_Copies;

      procedure Arrival_Exists
        (Storage_Root, Root : String;
         Arrival : String;
         Exists, Complete : out Boolean)
      is
         Key : constant String := Cache_Key (Storage_Root, Root);
      begin
         Exists := False;
         Complete := False;
         if not Timelines.Contains (Key) or else Arrival = "" then
            return;
         end if;
         declare
            S : constant Timeline_State_Access := Timelines.Element (Key);
         begin
            Touch (S);
            if Bloom_Surely_Absent (S.Arrival_Bloom, Arrival) then
               Complete := True;
               return;
            end if;
            if S.Recent_By_Arrival.Contains (Arrival) then
               Exists := True;
               Complete := True;
               return;
            end if;
         end;
         declare
            Matches     : Present_Maps.Map;
            Header_Seen : Boolean := False;
            Failed      : Boolean := False;

            procedure Take_Line (Line : String; Continue : out Boolean) is
               Kind         : Character;
               File, Bucket : Unbounded_String;
               State        : Maildir.Copy_State;
               Name         : Names.Copy_Name;
               Valid        : Boolean;
            begin
               Continue := not Failed;
               if Failed then
                  return;
               end if;
               if not Header_Seen then
                  if Line = Header then
                     Header_Seen := True;
                  else
                     Failed := True;
                  end if;
                  return;
               end if;
               Parse_Index_Line
                 (Line, Kind, File, State, Bucket, Name, Valid);
               if not Valid then
                  Failed := True;
                  Continue := False;
                  return;
               end if;
                     if Kind = 'R' then
                  if To_String (Name.Arrival) = Arrival
                    and then Matches.Contains (To_String (File))
                  then
                     Matches.Delete (To_String (File));
                  end if;
               elsif To_String (Name.Arrival) = Arrival then
                  Matches.Include (To_String (File), 1);
               end if;
            end Take_Line;

            Scan_Complete : Boolean;
         begin
            Reads := (if Reads = Natural'Last then 0 else Reads + 1);
            Dasyure_FS.For_Each_Line_Under
              (Storage_Root, Index_Path (Root),
               Take_Line'Access, Scan_Complete);
            Complete :=
              not Failed and then Scan_Complete and then Header_Seen;
            Exists := Complete and then not Matches.Is_Empty;
         end;
      exception
         when others =>
            Exists := False;
            Complete := False;
      end Arrival_Exists;

      procedure Next_Bucket
        (Storage_Root, Root : String;
         State : Maildir.Copy_State;
         Bucket : out Unbounded_String;
         Complete : out Boolean)
      is
         Key : constant String := Cache_Key (Storage_Root, Root);
      begin
         Bucket := Null_Unbounded_String;
         Complete := False;
         if not Timelines.Contains (Key) then
            return;
         end if;
         declare
            S    : constant Timeline_State_Access :=
              Timelines.Element (Key);
            Free : Natural := 0;
         begin
            Touch (S);
            for N in 1 .. S.Highest (State) loop
               declare
                  B_Key : constant String :=
                    Bucket_Key (State, Bucket_Image (N));
                  Count : constant Natural :=
                    (if S.Buckets.Contains (B_Key)
                     then S.Buckets.Element (B_Key)
                     else 0);
               begin
                  if Count < Maildir.Bucket_Size then
                     Free := N;
                     exit;
                  end if;
               end;
            end loop;
            if Free = 0 then
               Free := Natural'Min (S.Highest (State) + 1, 9_999);
            end if;
            Bucket := To_Unbounded_String (Bucket_Image (Free));
            Complete := True;
         end;
      exception
         when others =>
            Bucket := Null_Unbounded_String;
            Complete := False;
      end Next_Bucket;

      procedure Checkpoint_All is
      begin
         while not Timelines.Is_Empty loop
            declare
               Position : constant Timeline_Maps.Cursor :=
                 Timelines.First;
               Key : constant String := Timeline_Maps.Key (Position);
               S   : constant Timeline_State_Access :=
                 Timeline_Maps.Element (Position);
               Ignored : constant Boolean := Checkpoint_State (S);
               pragma Unreferenced (Ignored);
            begin
               Drop_State (Key);
            end;
         end loop;
         Total_Bytes := 0;
      exception
         when others =>
            Total_Bytes := 0;
      end Checkpoint_All;

      procedure Set_Cap (Bytes : Natural) is
      begin
         Cap := Bytes;
         Enforce_Cap ("", False);
      end Set_Cap;

      procedure Forget (Storage_Root, Root : String) is
      begin
         Drop_State (Cache_Key (Storage_Root, Root));
      end Forget;

      procedure Forget_Owner (Storage_Root : String) is
         Victim : Unbounded_String;
         Found  : Boolean;
      begin
         loop
            Found := False;
            for Cursor in Timelines.Iterate loop
               declare
                  S : constant Timeline_State_Access :=
                    Timeline_Maps.Element (Cursor);
               begin
                  if To_String (S.Storage_Root) = Storage_Root then
                     Victim := To_Unbounded_String (Timeline_Maps.Key (Cursor));
                     Found := True;
                     exit;
                  end if;
               end;
            end loop;
            exit when not Found;
            Drop_State (To_String (Victim));
         end loop;
      end Forget_Owner;

      procedure Forget_All is
         Victim : Unbounded_String;
         Found  : Boolean;
      begin
         loop
            Found := False;
            for Cursor in Timelines.Iterate loop
               Victim := To_Unbounded_String (Timeline_Maps.Key (Cursor));
               Found := True;
               exit;
            end loop;
            exit when not Found;
            Drop_State (To_String (Victim));
         end loop;
      end Forget_All;

      function Bytes return Natural is (Total_Bytes);
      function Count return Natural is (Natural (Timelines.Length));
      function Read_Count return Natural is (Reads);
   end Cache_Type;

   Cache : Cache_Type;

   procedure Prepare
     (Storage_Root, Root : String;
      Status             : out Prepare_Status)
   is
   begin
      Cache.Prepare (Storage_Root, Root, Status);
   end Prepare;

   procedure Rebuild
     (Storage_Root, Root : String;
      List               : Maildir.Listing;
      Success            : out Boolean)
   is
   begin
      Cache.Rebuild (Storage_Root, Root, List, Success);
   end Rebuild;

   procedure Begin_Mutation
     (Storage_Root, Root : String;
      Success            : out Boolean)
   is
   begin
      Cache.Begin_Mutation (Storage_Root, Root, Success);
   end Begin_Mutation;

   procedure Record_Place
     (Storage_Root, Root : String;
      State              : Maildir.Copy_State;
      Bucket             : String;
      Name               : Names.Copy_Name;
      Success            : out Boolean)
   is
   begin
      Cache.Record_Place (Storage_Root, Root, State, Bucket, Name, Success);
   end Record_Place;

   procedure Record_Move
     (Storage_Root, Root : String;
      Item               : Maildir.Copy;
      To_State           : Maildir.Copy_State;
      Bucket             : String;
      Success            : out Boolean)
   is
   begin
      Cache.Record_Move
        (Storage_Root, Root, Item, To_State, Bucket, Success);
   end Record_Move;

   procedure Record_Remove
     (Storage_Root, Root : String;
      Item               : Maildir.Copy;
      Success            : out Boolean)
   is
   begin
      Cache.Record_Remove (Storage_Root, Root, Item, Success);
   end Record_Remove;

   procedure Finish_Mutation
     (Storage_Root, Root : String;
      Success            : out Boolean)
   is
   begin
      Cache.Finish_Mutation (Storage_Root, Root, Success);
   end Finish_Mutation;

   procedure Find_Copies
     (Storage_Root, Root : String;
      Entry_MD5          : String := "";
      Object_MD5         : String := "";
      Copies             : out Maildir.Copy_Vectors.Vector;
      Complete           : out Boolean)
   is
   begin
      Cache.Find_Copies
        (Storage_Root, Root, Entry_MD5, Object_MD5, Copies, Complete);
   end Find_Copies;

   procedure Arrival_Exists
     (Storage_Root, Root : String;
      Arrival            : String;
      Exists             : out Boolean;
      Complete           : out Boolean)
   is
   begin
      Cache.Arrival_Exists (Storage_Root, Root, Arrival, Exists, Complete);
   end Arrival_Exists;

   procedure Next_Bucket
     (Storage_Root, Root : String;
      State              : Maildir.Copy_State;
      Bucket             : out Unbounded_String;
      Complete           : out Boolean)
   is
   begin
      Cache.Next_Bucket (Storage_Root, Root, State, Bucket, Complete);
   end Next_Bucket;

   function Index_Reads return Natural is (Cache.Read_Count);

   procedure Checkpoint_All is
   begin
      Cache.Checkpoint_All;
   end Checkpoint_All;

   procedure Forget (Storage_Root, Root : String) is
   begin
      Cache.Forget (Storage_Root, Root);
   end Forget;

   procedure Forget_Owner (Storage_Root : String) is
   begin
      Cache.Forget_Owner (Storage_Root);
   end Forget_Owner;

   procedure Forget_All is
   begin
      Cache.Forget_All;
   end Forget_All;

   procedure Set_Memory_Cap (Bytes : Natural) is
   begin
      Cache.Set_Cap (Bytes);
   end Set_Memory_Cap;

   function Cached_Bytes return Natural is (Cache.Bytes);
   function Cached_Timelines return Natural is (Cache.Count);

end Dasyure_Timeline_Index;
