with Ada.Characters.Handling;
with Ada.Directories;

with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Remote_Policy_Rows;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Policy_Flags is

   use type Stabbypossum_FS.Bounded_Read_Status;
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

end Stabbypossum_Policy_Flags;
