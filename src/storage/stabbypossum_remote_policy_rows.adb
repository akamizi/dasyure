with Ada.Calendar;
with Ada.Directories;

with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Policy_Flags;
with Stabbypossum_Policy_Reasons;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Remote_Policy_Rows is

   use Stabbypossum_Remote_Policy;
   use type Stabbypossum_FS.Bounded_Read_Status;
   package Reasons renames Stabbypossum_Policy_Reasons;

   Schema : constant := 1;
   Max_Row_Bytes : constant := 16_384;

   function Instance_Table (Base : String) return String is
     (Ada.Directories.Compose (Base, "policy"));

   function User_Table (Base, Uid : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Ada.Directories.Compose (Base, "user"), Uid),
         "policy"));

   function Path (Table, Target : String) return String is
     (Ada.Directories.Compose (Table, GNAT.MD5.Digest (Target) & ".json"));

   function Period_Name (Per : Period) return String is
     (case Per is
        when Per_Hour  => "hour",
        when Per_Day   => "day",
        when Per_Week  => "week",
        when Per_Month => "month");

   function Parse_Period (Name : String; Per : out Period) return Boolean is
   begin
      for Candidate in Period loop
         if Period_Name (Candidate) = Name then
            Per := Candidate;
            return True;
         end if;
      end loop;
      Per := Per_Day;
      return False;
   end Parse_Period;

   function Parse_Reason
     (Name : String; Item : out Reasons.Reason) return Boolean is
   begin
      for Candidate in Reasons.Reason loop
         if Reasons.Id (Candidate) = Name
           or else Reasons.Name (Candidate) = Name
           or else Reasons.Is_Old_Name (Candidate, Name)
         then
            Item := Candidate;
            return True;
         end if;
      end loop;
      Item := Reasons.Antisocial;
      return False;
   end Parse_Reason;

   procedure Log_Unreadable (Table, Target, Why : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "remote.policy",
         Event   => "row-unreadable",
         Reason  => Why,
         File    => "src/storage/stabbypossum_remote_policy_rows.adb",
         Line    => 1,
         Site    => "xulf-4f2c8e61-9a3b-4d17-b5e0-7c1a6d9f2b48",
         Extra   =>
           Stabbypossum_Log.Field ("table", Table)
           & Stabbypossum_Log.Field ("target", Target)
           & Stabbypossum_Log.Field ("applied", "Antisocial"),
         Required_Fields => "table,target,applied");
   end Log_Unreadable;

   function Effective (Item : Row; Instance : Boolean) return Limit is
      Rule  : Limit;
      Known : Reasons.Reason;
   begin
      if Item.Resurrected then
         return No_Penalty;
      elsif Item.Has_Values then
         Rule := Item.Values;
      elsif Parse_Reason (To_String (Item.Reason), Known) then
         Rule := Reasons.Weights (Known);
      elsif Item.Has_Flag then
         Rule := Item.Flag_Values;
      else
         --  Only a damaged file gets here; Load already said so at ERR.
         --  It was most likely a block, and freeing it would let the
         --  account through unnoticed.
         Rule := Reasons.Weights (Reasons.Antisocial);
      end if;
      --  Purge keeps the target out whatever the reason says.
      if Item.Purge then
         Rule.Maximum := 0;
      end if;
      return (if Instance then For_Instance (Rule) else Rule);
   end Effective;

   function To_Row (Table : String; Item : Value) return Row is
      Result : Row;
      Per    : Period;
      Known  : Reasons.Reason;
   begin
      Result.Target := To_Unbounded_String (String_Field (Item, "target"));
      Result.Reason := To_Unbounded_String
        (if String_Field (Item, "flag") /= ""
         then String_Field (Item, "flag")
         else String_Field (Item, "reason"));
      Result.Origin := To_Unbounded_String (String_Field (Item, "origin"));
      Result.Resurrected := Boolean_Field (Item, "resurrected");
      Result.Created := Natural_Field (Item, "created");
      Result.Changed := Natural_Field (Item, "changed");
      Result.Purge := Boolean_Field (Item, "purge");
      Result.Purged := Natural_Field (Item, "purged");
      if Has_Field (Item, "maximum") then
         if Parse_Period (String_Field (Item, "period"), Per) then
            Result.Has_Values := True;
            Result.Values :=
              (Latency => Natural'Min
                 (Natural_Field (Item, "latency"), Max_Latency_Seconds),
               Maximum => Natural'Min
                 (Natural_Field (Item, "maximum"), Max_Count),
               Per     => Per,
               --  A row written before the expiry takes the default.
               Expiry  =>
                 (if Has_Field (Item, "expiry")
                  then Natural'Min
                         (Natural_Field (Item, "expiry"), Max_Latency_Seconds)
                  else Default_Expiry
                         (Natural'Min
                            (Natural_Field (Item, "maximum"), Max_Count))));
         else
            Log_Unreadable (Table, To_String (Result.Target), "bad-period");
         end if;
      end if;
      --  A row stored with a built-in's name, new or old, is read with
      --  its UUID.
      if Parse_Reason (To_String (Result.Reason), Known) then
         Result.Reason := To_Unbounded_String (Reasons.Id (Known));
      end if;
      return Result;
   end To_Row;

   --  A user's table is read with the user's folder as Base, which holds
   --  user.json; the instance's folder is two up from it.
   function Instance_Base (Base : String) return String is
     (if Stabbypossum_FS.Exists_Under
           (Base, Ada.Directories.Compose (Base, "user.json"))
      then Ada.Directories.Containing_Directory
             (Ada.Directories.Containing_Directory (Base))
      else Base);

   --  An added flag by its UUID, or by the name a row written before the
   --  UUIDs carries; that one may have no UUID yet, when the start could
   --  not move it, and its numbers still hold.
   function Find_Flag
     (Base, Text : String; Found : out Stabbypossum_Policy_Flags.Flag)
      return Boolean is
     (if Stabbypossum_Policy_Flags.Is_Id (Text)
      then Stabbypossum_Policy_Flags.Find_Id (Base, Text, Found)
      else Stabbypossum_Policy_Flags.Find
             (Base, Text, Found, Unmoved => True));

   procedure Attach_Flag (Base : String; Item : in out Row) is
      Known : Reasons.Reason;
      Found : Stabbypossum_Policy_Flags.Flag;
   begin
      Item.Has_Flag := False;
      if not Parse_Reason (To_String (Item.Reason), Known)
        and then Find_Flag (Base, To_String (Item.Reason), Found)
      then
         Item.Has_Flag := not Item.Has_Values;
         Item.Flag_Values := Found.Values;
         if To_String (Found.Id) /= "" then
            Item.Reason := Found.Id;
         end if;
      end if;
   exception
      when others =>
         Item.Has_Flag := False;
   end Attach_Flag;

   function Resolve (Base, Text : String) return String is
      Known : Reasons.Reason;
      Found : Stabbypossum_Policy_Flags.Flag;
   begin
      if Parse_Reason (Text, Known) then
         return Reasons.Id (Known);
      elsif Find_Flag (Base, Text, Found) then
         --  "" for a flag not moved yet: the row keeps its name.
         return To_String (Found.Id);
      else
         return "";
      end if;
   exception
      when others =>
         return "";
   end Resolve;

   function Flag_Name (Base, Id : String) return String is
      Known : Reasons.Reason;
      Found : Stabbypossum_Policy_Flags.Flag;
   begin
      if Parse_Reason (Id, Known) then
         return Reasons.Name (Known);
      elsif Find_Flag (Base, Id, Found) then
         return To_String (Found.Name);
      else
         return Id;
      end if;
   exception
      when others =>
         return Id;
   end Flag_Name;

   function Load (Base, Table, File : String; Item : out Row) return Boolean
   is
      Known  : Reasons.Reason;
      Raw    : Unbounded_String;
      Status : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Item := (others => <>);
      Stabbypossum_FS.Read_Exact_File_Under
        (Base, File, Max_Row_Bytes, Raw, Status);
      if Status /= Stabbypossum_FS.Read_Succeeded then
         return False;
      end if;
      declare
         Data : constant Value := Read (To_String (Raw));
      begin
         if Kind (Data) /= Object_Value
           or else String_Field (Data, "target") = ""
         then
            Log_Unreadable (Table, File, "not-a-row");
            return False;
         end if;
         Item := To_Row (Table, Data);
         if not Parse_Reason (To_String (Item.Reason), Known) then
            Attach_Flag (Instance_Base (Base), Item);
            if not Item.Has_Values and then not Item.Has_Flag then
               Log_Unreadable
                 (Table, To_String (Item.Target), "unknown-reason");
            end if;
         end if;
         return True;
      end;
   exception
      when others =>
         Log_Unreadable (Table, File, "not-a-row");
         return False;
   end Load;

   function Find (Base, Table, Target : String; Item : out Row) return Boolean
   is
      File : constant String := Path (Table, Target);
   begin
      Item := (others => <>);
      return Stabbypossum_FS.Exists_Under (Base, File)
        and then Load (Base, Table, File, Item)
        and then To_String (Item.Target) = Target;
   exception
      when others =>
         return False;
   end Find;

   function Save (Base, Table : String; Item : Row) return Boolean is
      Data   : Value := Create_Object;
      Target : constant String := To_String (Item.Target);
      --  Whatever the caller named the flag with, the row stores its
      --  UUID; a name nothing knows is kept as it came.
      Id     : constant String :=
        Resolve (Instance_Base (Base), To_String (Item.Reason));
   begin
      if Target = "" then
         return False;
      end if;
      Set_Field (Data, "schema", Integer'(Schema));
      Set_Field (Data, "target", Target);
      if Id /= "" then
         Set_Field (Data, "flag", Id);
      else
         Set_Field (Data, "reason", To_String (Item.Reason));
      end if;
      Set_Field (Data, "origin", To_String (Item.Origin));
      Set_Field (Data, "resurrected", Item.Resurrected);
      Set_Field (Data, "created", Item.Created);
      Set_Field (Data, "changed", Item.Changed);
      if Item.Purge then
         Set_Field (Data, "purge", True);
         Set_Field (Data, "purged", Item.Purged);
      end if;
      if Item.Has_Values then
         Set_Field (Data, "latency", Item.Values.Latency);
         Set_Field (Data, "maximum", Item.Values.Maximum);
         Set_Field (Data, "period", Period_Name (Item.Values.Per));
         Set_Field (Data, "expiry", Item.Values.Expiry);
      end if;
      return Stabbypossum_FS.Create_Path_Under (Base, Table)
        and then Stabbypossum_FS.Write_Text_File_Under
          (Base, Path (Table, Target), Write (Data));
   exception
      when others =>
         return False;
   end Save;

   function Remove (Base, Table, Target : String) return Boolean is
      File : constant String := Path (Table, Target);
   begin
      return not Stabbypossum_FS.Exists_Under (Base, File)
        or else Stabbypossum_FS.Delete_File_Under (Base, File);
   exception
      when others =>
         return False;
   end Remove;

   function Scan
     (Base, Table : String;
      Process     : not null access procedure (Item : Row)) return Boolean
   is
      Read_OK : Boolean := True;

      procedure Visit (File : String) is
         Item : Row;
      begin
         if Load (Base, Table, File, Item) then
            Process (Item);
         else
            Read_OK := False;
         end if;
      exception
         when others =>
            Read_OK := False;
      end Visit;
   begin
      if not Stabbypossum_FS.Exists_Under (Base, Table) then
         return True;
      end if;
      return Stabbypossum_FS.Scan_Immediate_Files_Under (Table, Visit'Access)
        and then Read_OK;
   exception
      when others =>
         return False;
   end Scan;

   function Uses (Base, Id : String; Count : out Natural) return Boolean is
      Read_OK : Boolean := True;

      procedure Visit (Item : Row) is
      begin
         if To_String (Item.Reason) = Id then
            Count := Count + 1;
         end if;
      end Visit;

      procedure Visit_User (Folder : String) is
      begin
         if not Scan (Base, Ada.Directories.Compose (Folder, "policy"),
                      Visit'Access)
         then
            Read_OK := False;
         end if;
      end Visit_User;

      Users : constant String := Ada.Directories.Compose (Base, "user");
   begin
      Count := 0;
      if not Scan (Base, Instance_Table (Base), Visit'Access) then
         Read_OK := False;
      end if;
      if Stabbypossum_FS.Exists_Under (Base, Users)
        and then not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
                       (Users, Visit_User'Access)
      then
         Read_OK := False;
      end if;
      return Read_OK;
   exception
      when others =>
         return False;
   end Uses;

   function Now_Seconds return Natural is
      use type Ada.Calendar.Time;
      Raw : constant Duration :=
        Ada.Calendar.Clock - Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
   begin
      return (if Raw <= 0.0 then 0
              elsif Raw >= Duration (Natural'Last) then Natural'Last
              else Natural (Raw));
   exception
      when others =>
         return 0;
   end Now_Seconds;

   function Is_Automatic (Item : Row) return Boolean is
     (To_String (Item.Origin) not in
        Origin_Hand | Origin_Client | Origin_Import | Origin_Conversion
        | Origin_Unanswered_Follow);

   function Is_Block (Item : Row; Instance : Boolean) return Boolean is
     (not Item.Resurrected
      and then Stabbypossum_Remote_Policy.Is_Block
        (Effective (Item, Instance)));

   function Active
     (Base, Table, Target : String; Item : out Row) return Boolean is
   begin
      return Find (Base, Table, Target, Item) and then not Item.Resurrected;
   end Active;

   function Put
     (Base, Table, Target : String;
      Reason     : String;
      Origin     : String;
      Instance   : Boolean;
      Has_Values : Boolean := False;
      Values     : Limit := No_Penalty) return Boolean
   is
      Old  : Row;
      Item : Row;
      Now  : constant Natural := Now_Seconds;
   begin
      if Target = "" then
         return False;
      end if;
      Item :=
        (Target      => To_Unbounded_String (Target),
         Reason      => To_Unbounded_String (Reason),
         Origin      => To_Unbounded_String (Origin),
         Has_Values  => Has_Values,
         Values      => Values,
         Resurrected => False,
         Created     => Now,
         Changed     => Now,
         Has_Flag    => False,
         Flag_Values => No_Penalty,
         Purge       => False,
         Purged      => 0);
      --  An added flag's numbers, so a block it stands for is one here.
      Attach_Flag (Instance_Base (Base), Item);
      if Find (Base, Table, Target, Old) then
         if not Old.Resurrected
           and then (Is_Block (Old, Instance)
                     or else not Is_Block (Item, Instance))
         then
            return True;
         end if;
         Item.Created := Old.Created;
         Item.Purge := Old.Purge;
         Item.Purged := Old.Purged;
      end if;
      return Save (Base, Table, Item);
   end Put;

   function Resurrect (Base, Table, Target : String) return Boolean is
      Item : Row;
   begin
      if not Active (Base, Table, Target, Item)
        or else not Is_Automatic (Item)
      then
         return True;
      end if;
      Item.Resurrected := True;
      Item.Changed := Now_Seconds;
      return Save (Base, Table, Item);
   end Resurrect;

   function Migrate (Base : String) return Boolean is
      All_OK : Boolean := True;

      procedure Visit_Table (Root, Table : String) is
         procedure Visit (File : String) is
            Raw    : Unbounded_String;
            Status : Stabbypossum_FS.Bounded_Read_Status;
            Item   : Row;
         begin
            Stabbypossum_FS.Read_Exact_File_Under
              (Root, File, Max_Row_Bytes, Raw, Status);
            if Status /= Stabbypossum_FS.Read_Succeeded then
               All_OK := False;
               Log_Unreadable (Table, File, "unreadable");
            else
               declare
                  Data : constant Value := Read (To_String (Raw));
               begin
                  --  Already moved; or numbers the row could not read,
                  --  which writing it again would lose: left as it is.
                  if String_Field (Data, "flag") /= ""
                    or else not Load (Root, Table, File, Item)
                    or else (Has_Field (Data, "maximum")
                             and then not Item.Has_Values)
                    or else Resolve (Base, To_String (Item.Reason)) = ""
                  then
                     null;
                  elsif not Save (Root, Table, Item) then
                     All_OK := False;
                     Log_Unreadable (Table, File, "not-migrated");
                  end if;
               end;
            end if;
         exception
            when others =>
               All_OK := False;
               Log_Unreadable (Table, File, "not-migrated");
         end Visit;
      begin
         if Stabbypossum_FS.Exists_Under (Root, Table)
           and then not Stabbypossum_FS.Scan_Immediate_Files_Under
             (Table, Visit'Access)
         then
            All_OK := False;
         end if;
      end Visit_Table;

      procedure Visit_User (Folder : String) is
      begin
         Visit_Table (Folder, Ada.Directories.Compose (Folder, "policy"));
      end Visit_User;

      Users : constant String := Ada.Directories.Compose (Base, "user");
   begin
      Visit_Table (Base, Instance_Table (Base));
      if Stabbypossum_FS.Exists_Under (Base, Users)
        and then not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
                       (Users, Visit_User'Access)
      then
         All_OK := False;
      end if;
      return All_OK;
   exception
      when others =>
         return False;
   end Migrate;

end Stabbypossum_Remote_Policy_Rows;
