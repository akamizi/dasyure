with Ada.Characters.Handling;
with Ada.Directories;

with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Policy_Reasons;
with Stabbypossum_Remote_Policy_Rows;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Policy_Flags is

   use type Stabbypossum_FS.Bounded_Read_Status;
   package Reasons renames Stabbypossum_Policy_Reasons;
   package Rows renames Stabbypossum_Remote_Policy_Rows;

   Schema : constant := 1;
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

   function Path (Base, Name : String) return String is
     (Ada.Directories.Compose
        (Table (Base), GNAT.MD5.Digest (Lower (Name)) & ".json"));

   function Valid_Name (Name : String) return Boolean is
      Count : Natural := 0;
      I     : Positive := Name'First;
   begin
      if Name'Length = 0
        or else Name (Name'First) = ' ' or else Name (Name'Last) = ' '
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
           (Name    => To_Unbounded_String (String_Field (Data, "name")),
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

   function Find (Base, Name : String; Item : out Flag) return Boolean is
      File : constant String := Path (Base, Name);
   begin
      Item := (others => <>);
      return Name /= ""
        and then Stabbypossum_FS.Exists_Under (Base, File)
        and then Load (Base, File, Item)
        and then Lower (To_String (Item.Name)) = Lower (Name);
   exception
      when others =>
         return False;
   end Find;

   function Save (Base : String; Item : Flag) return Boolean is
      Data : Value := Create_Object;
      Name : constant String := To_String (Item.Name);
   begin
      if not Valid_Name (Name) then
         return False;
      end if;
      Set_Field (Data, "schema", Integer'(Schema));
      Set_Field (Data, "name", Name);
      Set_Field (Data, "latency", Item.Values.Latency);
      Set_Field (Data, "maximum", Item.Values.Maximum);
      Set_Field (Data, "period", Rows.Period_Name (Item.Values.Per));
      Set_Field (Data, "expiry", Item.Values.Expiry);
      Set_Field (Data, "created", Item.Created);
      return Stabbypossum_FS.Create_Path_Under (Base, Table (Base))
        and then Stabbypossum_FS.Write_Text_File_Under
          (Base, Path (Base, Name), Write (Data));
   exception
      when others =>
         return False;
   end Save;

   function Remove (Base, Name : String) return Boolean is
      File : constant String := Path (Base, Name);
   begin
      return not Stabbypossum_FS.Exists_Under (Base, File)
        or else Stabbypossum_FS.Delete_File_Under (Base, File);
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

end Stabbypossum_Policy_Flags;
