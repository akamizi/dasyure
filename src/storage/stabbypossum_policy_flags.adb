with Ada.Characters.Handling;
with Ada.Directories;

with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Policy_Reasons;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Unpredictable_Token;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Policy_Flags is

   use type Stabbypossum_FS.Bounded_Read_Status;
   package Reasons renames Stabbypossum_Policy_Reasons;
   package Rows renames Stabbypossum_Remote_Policy_Rows;

   --  2: the UUID is the flag; 1 was filed under its name's md5.
   Schema : constant := 2;
   Max_Flag_Bytes : constant := 4_096;

   --  ASCII letters only: a byte of a longer UTF-8 character is left as
   --  it is.
   function Lower (Text : String) return String is
      Result : String := Text;
   begin
      for C of Result loop
         if C in 'A' .. 'Z' then
            C := Ada.Characters.Handling.To_Lower (C);
         end if;
      end loop;
      return Result;
   end Lower;

   function Same_Name (A, B : String) return Boolean is
     (Lower (A) = Lower (B));

   function Table (Base : String) return String is
     (Ada.Directories.Compose (Base, "flags"));

   function Path (Base, Id : String) return String is
     (Ada.Directories.Compose (Table (Base), Id & ".json"));

   function Is_Id (Text : String) return Boolean is
   begin
      if Text'Length /= 36 then
         return False;
      end if;
      for I in Text'Range loop
         if I - Text'First in 8 | 13 | 18 | 23 then
            if Text (I) /= '-' then
               return False;
            end if;
         elsif Text (I) not in '0' .. '9' | 'a' .. 'f' then
            return False;
         end if;
      end loop;
      return True;
   end Is_Id;

   --  32 lower-case hex digits shaped as a version 4 UUID, variant 10,
   --  as RFC 9562 has it.
   function Id_From_Hex (Raw : String) return String is
      Hex : String := Raw;
      Variant : constant String := "89ab";
   begin
      Hex (Hex'First + 12) := '4';
      Hex (Hex'First + 16) :=
        Variant (Variant'First
                 + Character'Pos (Hex (Hex'First + 16)) mod 4);
      return Hex (Hex'First .. Hex'First + 7) & "-"
        & Hex (Hex'First + 8 .. Hex'First + 11) & "-"
        & Hex (Hex'First + 12 .. Hex'First + 15) & "-"
        & Hex (Hex'First + 16 .. Hex'First + 19) & "-"
        & Hex (Hex'First + 20 .. Hex'First + 31);
   end Id_From_Hex;

   function New_Id return String is
     (Id_From_Hex (Stabbypossum_Unpredictable_Token.Random_Hex (32)));

   function Valid_Name (Name : String) return Boolean is
      Count : Natural := 0;
      I     : Positive := Name'First;
   begin
      --  A name shaped as a UUID would be read as one in a row.
      if Name'Length = 0
        or else Name (Name'First) = ' ' or else Name (Name'Last) = ' '
        or else Is_Id (Name)
      then
         return False;
      end if;
      while I <= Name'Last loop
         declare
            Lead : constant Natural := Character'Pos (Name (I));
            Size : constant Natural :=
              (if Lead < 16#80# then 1
               elsif Lead in 16#C2# .. 16#DF# then 2
               elsif Lead in 16#E0# .. 16#EF# then 3
               elsif Lead in 16#F0# .. 16#F4# then 4
               else 0);
         begin
            if Size = 0 or else I + Size - 1 > Name'Last then
               return False;
            elsif Size = 1 then
               --  The comma and the double quote would split the CSV
               --  line of the export; control characters are not text.
               if Lead < 16#20# or else Lead = 16#7F#
                 or else Name (I) in ',' | '"'
                 or else (Name (I) = ' ' and then Name (I + 1) = ' ')
               then
                  return False;
               end if;
            else
               for K in I + 1 .. I + Size - 1 loop
                  if Character'Pos (Name (K)) not in 16#80# .. 16#BF# then
                     return False;
                  end if;
               end loop;
               --  The C1 controls, U+0080 to U+009F.
               if Lead = 16#C2#
                 and then Character'Pos (Name (I + 1)) < 16#A0#
               then
                  return False;
               end if;
            end if;
            Count := Count + 1;
            I := I + Size;
         end;
      end loop;
      return Count <= Max_Name_Length;
   end Valid_Name;

   function Is_Builtin (Name : String) return Boolean is
   begin
      for R in Reasons.Reason loop
         if Lower (Name) = Lower (Reasons.Name (R))
           or else Reasons.Is_Old_Name (R, Lower (Name))
           or else Reasons.Is_Old_Name (R, Name)
         then
            return True;
         end if;
      end loop;
      return False;
   end Is_Builtin;

   procedure Log_Unreadable (File : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "remote.policy",
         Event   => "flag-unreadable",
         Reason  => "not-a-flag",
         File    => "src/storage/stabbypossum_policy_flags.adb",
         Line    => 1,
         Site    => "xulf-352346fc-3b55-4be7-be46-914ac887ff53",
         Extra   => Stabbypossum_Log.Field ("path", File),
         Required_Fields => "path");
   end Log_Unreadable;

   function Load (Base, File : String; Item : out Flag) return Boolean is
      Raw    : Unbounded_String;
      Status : Stabbypossum_FS.Bounded_Read_Status;
      Per    : Stabbypossum_Remote_Policy.Period;
   begin
      Item := (others => <>);
      Stabbypossum_FS.Read_Exact_File_Under
        (Base, File, Max_Flag_Bytes, Raw, Status);
      if Status /= Stabbypossum_FS.Read_Succeeded then
         return False;
      end if;
      declare
         Data : constant Value := Read (To_String (Raw));
      begin
         if Kind (Data) /= Object_Value
           or else not Valid_Name (String_Field (Data, "name"))
           or else not Rows.Parse_Period (String_Field (Data, "period"), Per)
         then
            Log_Unreadable (File);
            return False;
         end if;
         Item :=
           (Id      => To_Unbounded_String
              (if Is_Id (String_Field (Data, "id"))
               then String_Field (Data, "id") else ""),
            Name    => To_Unbounded_String (String_Field (Data, "name")),
            Values  =>
              (Latency => Natural'Min
                 (Natural_Field (Data, "latency"),
                  Stabbypossum_Remote_Policy.Max_Latency_Seconds),
               Maximum => Natural'Min
                 (Natural_Field (Data, "maximum"),
                  Stabbypossum_Remote_Policy.Max_Count),
               Per     => Per,
               --  A flag made before the expiry takes the default.
               Expiry  =>
                 (if Has_Field (Data, "expiry")
                  then Natural'Min
                         (Natural_Field (Data, "expiry"),
                          Stabbypossum_Remote_Policy.Max_Latency_Seconds)
                  else Stabbypossum_Remote_Policy.Default_Expiry
                         (Natural'Min
                            (Natural_Field (Data, "maximum"),
                             Stabbypossum_Remote_Policy.Max_Count)))),
            Created => Natural_Field (Data, "created"));
         return True;
      end;
   exception
      when others =>
         Log_Unreadable (File);
         return False;
   end Load;

   function Find_Id (Base, Id : String; Item : out Flag) return Boolean is
   begin
      Item := (others => <>);
      return Is_Id (Id)
        and then Stabbypossum_FS.Exists_Under (Base, Path (Base, Id))
        and then Load (Base, Path (Base, Id), Item)
        and then To_String (Item.Id) = Id;
   exception
      when others =>
         return False;
   end Find_Id;

   function Find
     (Base, Name : String; Item : out Flag; Unmoved : Boolean := False)
      return Boolean
   is
      Found : Boolean := False;

      procedure Visit (One : Flag) is
      begin
         if not Found and then (Unmoved or else To_String (One.Id) /= "")
           and then Same_Name (To_String (One.Name), Name)
         then
            Item := One;
            Found := True;
         end if;
      end Visit;
   begin
      Item := (others => <>);
      if Name = "" then
         return False;
      end if;
      declare
         --  A table read in part still gives what it read; Load said
         --  why a file could not be, at ERR.
         Complete : constant Boolean := Scan (Base, Visit'Access);
         pragma Unreferenced (Complete);
      begin
         return Found;
      end;
   exception
      when others =>
         return False;
   end Find;

   function Unique_Name (Base, Wanted, Except : String) return String is
      function Taken (Name : String) return Boolean is
         Other : Flag;
      begin
         return Is_Builtin (Name)
           or else (Find (Base, Name, Other)
                    and then To_String (Other.Id) /= Except);
      end Taken;

      --  Wanted cut to Room characters, never inside one.
      function Cut (Room : Natural) return String is
         Count : Natural := 0;
         I     : Natural := Wanted'First;
      begin
         while I <= Wanted'Last and then Count < Room loop
            I := I + 1;
            while I <= Wanted'Last
              and then Character'Pos (Wanted (I)) in 16#80# .. 16#BF#
            loop
               I := I + 1;
            end loop;
            Count := Count + 1;
         end loop;
         return Wanted (Wanted'First .. I - 1);
      end Cut;
   begin
      if not Taken (Wanted) then
         return Wanted;
      end if;
      for N in 2 .. 999 loop
         declare
            Image  : constant String := Natural'Image (N);
            Suffix : constant String := "-" & Image (Image'First + 1 .. Image'Last);
            Stem   : constant String :=
              Cut (Natural'Max (1, Max_Name_Length - Suffix'Length));
         begin
            if not Taken (Stem & Suffix) then
               return Stem & Suffix;
            end if;
         end;
      end loop;
      --  A thousand flags of one name: eight hex digits of a UUID instead.
      declare
         Fresh : constant String := New_Id;
      begin
         return Cut (Max_Name_Length - 9) & "-"
           & Fresh (Fresh'First .. Fresh'First + 7);
      end;
   end Unique_Name;

   function Save (Base : String; Item : Flag) return Boolean is
      Data : Value := Create_Object;
      Id   : constant String := To_String (Item.Id);
      Name : constant String := To_String (Item.Name);
   begin
      if not Is_Id (Id) or else not Valid_Name (Name) then
         return False;
      end if;
      Set_Field (Data, "schema", Integer'(Schema));
      Set_Field (Data, "id", Id);
      Set_Field (Data, "name", Name);
      Set_Field (Data, "latency", Item.Values.Latency);
      Set_Field (Data, "maximum", Item.Values.Maximum);
      Set_Field (Data, "period", Rows.Period_Name (Item.Values.Per));
      Set_Field (Data, "expiry", Item.Values.Expiry);
      Set_Field (Data, "created", Item.Created);
      return Stabbypossum_FS.Create_Path_Under (Base, Table (Base))
        and then Stabbypossum_FS.Write_Text_File_Under
          (Base, Path (Base, Id), Write (Data));
   exception
      when others =>
         return False;
   end Save;

   function Remove (Base, Id : String) return Boolean is
   begin
      return Is_Id (Id)
        and then (not Stabbypossum_FS.Exists_Under (Base, Path (Base, Id))
                  or else Stabbypossum_FS.Delete_File_Under
                    (Base, Path (Base, Id)));
   exception
      when others =>
         return False;
   end Remove;

   function Scan
     (Base    : String;
      Process : not null access procedure (Item : Flag)) return Boolean
   is
      Read_OK : Boolean := True;

      procedure Visit (File : String) is
         Item : Flag;
      begin
         if Load (Base, File, Item) then
            Process (Item);
         else
            Read_OK := False;
         end if;
      exception
         when others =>
            Read_OK := False;
      end Visit;
   begin
      if not Stabbypossum_FS.Exists_Under (Base, Table (Base)) then
         return True;
      end if;
      return Stabbypossum_FS.Scan_Immediate_Files_Under
          (Table (Base), Visit'Access)
        and then Read_OK;
   exception
      when others =>
         return False;
   end Scan;

   function Migrate (Base : String) return Boolean is
      All_OK : Boolean := True;

      procedure Failed (File, Why : String) is
      begin
         All_OK := False;
         Stabbypossum_Log.Error_XULF
           (Context => "remote.policy",
            Event   => "flag-not-migrated",
            Reason  => Why,
            File    => "src/storage/stabbypossum_policy_flags.adb",
            Line    => 2,
            Extra   =>
              Stabbypossum_Log.Field ("path", File)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "path,retry");
      end Failed;

      function Is_Hex (Text : String) return Boolean is
        (for all C of Text => C in '0' .. '9' | 'a' .. 'f');

      procedure Visit (File : String) is
         Simple : constant String := Ada.Directories.Simple_Name (File);
         Item   : Flag;
         Moved  : Flag;
      begin
         if Simple'Length = 41
           and then Is_Id (Simple (Simple'First .. Simple'First + 35))
         then
            return;
         elsif Simple'Length /= 37
           or else Simple (Simple'First + 32 .. Simple'Last) /= ".json"
           or else not Is_Hex (Simple (Simple'First .. Simple'First + 31))
         then
            --  Neither a flag nor one filed under its name's md5: said,
            --  and left where it is; it holds no migration up.
            Log_Unreadable (File);
            return;
         elsif not Load (Base, File, Item) then
            Failed (File, "unreadable");
            return;
         end if;
         --  The UUID comes from the md5 the flag was filed under, so a
         --  move cut short and done again gives the same flag, name and
         --  all, not a second one.
         Item.Id := To_Unbounded_String
           (Id_From_Hex (Simple (Simple'First .. Simple'First + 31)));
         if Find_Id (Base, To_String (Item.Id), Moved) then
            Item := Moved;
         else
            Item.Name := To_Unbounded_String
              (Unique_Name (Base, To_String (Item.Name), To_String (Item.Id)));
         end if;
         if not Find_Id (Base, To_String (Item.Id), Moved)
           and then not Save (Base, Item)
         then
            Failed (File, "not-written");
         elsif not Stabbypossum_FS.Delete_File_Under (Base, File) then
            Failed (File, "old-file-kept");
         else
            Stabbypossum_Log.Info_XULF
              (Context => "remote.policy",
               Event   => "flag-migrated",
               Reason  => "uuid",
               File    => "src/storage/stabbypossum_policy_flags.adb",
               Line    => 3,
               Extra   =>
                 Stabbypossum_Log.Field ("flag", To_String (Item.Id))
                 & Stabbypossum_Log.Field ("name", To_String (Item.Name)),
               Required_Fields => "flag,name");
         end if;
      exception
         when others =>
            Failed (File, "exception");
      end Visit;
   begin
      if not Stabbypossum_FS.Exists_Under (Base, Table (Base)) then
         return True;
      end if;
      if not Stabbypossum_FS.Scan_Immediate_Files_Under
        (Table (Base), Visit'Access)
      then
         Failed (Table (Base), "folder-unreadable");
      end if;
      return All_OK;
   end Migrate;

end Stabbypossum_Policy_Flags;
