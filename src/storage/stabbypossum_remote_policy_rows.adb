with Ada.Calendar;
with Ada.Directories;

with GNAT.MD5;

with Stabbypossum_Block_Rules;
with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Policy_Flags;
with Stabbypossum_Policy_Levels;
with Stabbypossum_Policy_Reasons;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Remote_Policy_Rows is

   use Stabbypossum_Remote_Policy;
   use type Stabbypossum_FS.Bounded_Read_Status;
   package Reasons renames Stabbypossum_Policy_Reasons;
   package Levels renames Stabbypossum_Policy_Levels;
   use type Levels.Level;
   use type Reasons.Reason;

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
           & Stabbypossum_Log.Field ("applied", "None"),
         Required_Fields => "table,target,applied");
   end Log_Unreadable;

   function Effective (Item : Row; Instance : Boolean) return Limit is
      Rule : Limit;
   begin
      if Item.Resurrected then
         return No_Penalty;
      end if;
      Rule := Levels.Weights (Item.Level);
      --  Purge keeps the target out whatever the flag says.
      if Item.Purge then
         Rule.Maximum := 0;
      end if;
      return (if Instance then For_Instance (Rule) else Rule);
   end Effective;

   --  What a built-in reason of before became (doc/flags-five-levels.md).
   function Builtin_Level (Known : Reasons.Reason) return Levels.Level is
     (case Known is
        when Reasons.Client_Block | Reasons.Antisocial
           | Reasons.Not_ActivityPub => Levels.None,
        when Reasons.Client_Mute | Reasons.Malformed_ActivityPub
           | Reasons.Boost_Spam => Levels.Slow,
        when Reasons.Unresponsive => Levels.Chill,
        when Reasons.Missing_Host => Levels.None,
        when others => Levels.Nearest (Reasons.Weights (Known)));

   --  A user's table is read with the user's folder as Base, which holds
   --  user.json; the instance's folder is two up from it.
   function Instance_Base (Base : String) return String is
     (if Stabbypossum_FS.Exists_Under
           (Base, Ada.Directories.Compose (Base, "user.json"))
      then Ada.Directories.Containing_Directory
             (Ada.Directories.Containing_Directory (Base))
      else Base);

   --  A row as stored.  Written with the five flags, it names one; written
   --  before, it named a reason, an administrator's flag (by UUID or name)
   --  or numbers of its own, and is read as the nearest of the five.
   --  Anything else is None, as a damaged row was a block before, and
   --  Resolved is False: the migration leaves such a row as it is, and
   --  the administrator's flags with it, since a flag file that could not
   --  be read now may be read at the next start.  Legacy is True when the
   --  row is of before.  Base is the instance's folder.
   function To_Row
     (Base, Table : String;
      Item        : Value;
      Legacy      : out Boolean;
      Resolved    : out Boolean) return Row
   is
      Result : Row;
      Per    : Period;
      Known  : Reasons.Reason;
      Level  : Levels.Level;
      Found  : Boolean;
      Flag   : Stabbypossum_Policy_Flags.Flag;
      Text   : constant String :=
        (if String_Field (Item, "flag") /= ""
         then String_Field (Item, "flag")
         else String_Field (Item, "reason"));
   begin
      Result.Target := To_Unbounded_String (String_Field (Item, "target"));
      Result.Origin := To_Unbounded_String (String_Field (Item, "origin"));
      Result.Resurrected := Boolean_Field (Item, "resurrected");
      Result.Created := Natural_Field (Item, "created");
      Result.Changed := Natural_Field (Item, "changed");
      Result.Purge := Boolean_Field (Item, "purge");
      Result.Purged := Natural_Field (Item, "purged");
      Levels.Parse (Text, Level, Found);
      Legacy := not Found or else Has_Field (Item, "maximum");
      Resolved := True;
      if Has_Field (Item, "maximum")
        and then Parse_Period (String_Field (Item, "period"), Per)
      then
         Result.Level := Levels.Nearest
           ((Latency => Natural'Min
               (Natural_Field (Item, "latency"), Max_Latency_Seconds),
             Maximum => Natural'Min
               (Natural_Field (Item, "maximum"), Max_Count),
             Per     => Per,
             Expiry  => Default_Expiry_Seconds));
      elsif Found then
         Result.Level := Level;
      elsif Parse_Reason (Text, Known) then
         Result.Level := Builtin_Level (Known);
         if Known = Reasons.Missing_Host then
            Result.Origin := To_Unbounded_String (Origin_Missing_Host);
         end if;
      elsif (if Stabbypossum_Policy_Flags.Is_Id (Text)
             then Stabbypossum_Policy_Flags.Find_Id (Base, Text, Flag)
             else Stabbypossum_Policy_Flags.Find
                    (Base, Text, Flag, Unmoved => True))
      then
         Result.Level := Levels.Nearest (Flag.Values);
      else
         Result.Level := Levels.None;
         Resolved := False;
         Log_Unreadable (Table, To_String (Result.Target), "unknown-reason");
      end if;
      --  Purge goes with None only: deleting somebody and keeping them
      --  out is a block.  A Purge left on a milder flag -- ticked with
      --  Slow, or carried over by a mute or an unblock from a client app
      --  -- read as a block nobody could see on the page; it is read as
      --  the flag alone.
      if Result.Level /= Levels.None then
         Result.Purge := False;
         Result.Purged := 0;
      end if;
      return Result;
   end To_Row;

   function Load (Base, Table, File : String; Item : out Row) return Boolean
   is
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
         declare
            Legacy, Resolved : Boolean;
            pragma Unreferenced (Legacy, Resolved);
         begin
            Item := To_Row (Instance_Base (Base), Table, Data, Legacy, Resolved);
         end;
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
   begin
      if Target = "" then
         return False;
      end if;
      Set_Field (Data, "schema", Integer'(Schema));
      Set_Field (Data, "target", Target);
      Set_Field (Data, "flag", Levels.Name (Item.Level));
      Set_Field (Data, "origin", To_String (Item.Origin));
      Set_Field (Data, "resurrected", Item.Resurrected);
      Set_Field (Data, "created", Item.Created);
      Set_Field (Data, "changed", Item.Changed);
      if Item.Purge then
         Set_Field (Data, "purge", True);
         Set_Field (Data, "purged", Item.Purged);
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
        | Origin_Unanswered_Follow | Origin_Protocol_Check
        | Origin_Missing_Host);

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
      Level      : Levels.Level;
      Origin     : String;
      Instance   : Boolean) return Boolean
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
         Level       => Level,
         Origin      => To_Unbounded_String (Origin),
         Resurrected => False,
         Created     => Now,
         Changed     => Now,
         Purge       => False,
         Purged      => 0);
      if Find (Base, Table, Target, Old) then
         --  Only ever harsher (doc/block-rules.md, invariant 4).
         if not Stabbypossum_Block_Rules.Replaces
           (Old_Present     => True,
            Old_Resurrected => Old.Resurrected,
            Old_Is_Block    => Is_Block (Old, Instance),
            New_Is_Block    => Is_Block (Item, Instance))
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
                  Data     : constant Value := Read (To_String (Raw));
                  Legacy   : Boolean;
                  Resolved : Boolean;
               begin
                  if Kind (Data) = Object_Value
                    and then String_Field (Data, "target") /= ""
                  then
                     Item := To_Row (Base, Table, Data, Legacy, Resolved);
                     if not Resolved then
                        --  Left as it is, read as None; To_Row said so.
                        All_OK := False;
                     elsif Legacy and then not Save (Root, Table, Item) then
                        All_OK := False;
                        Log_Unreadable (Table, File, "not-migrated");
                     end if;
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
      --  Every row moved: the administrator's flags of before are read by
      --  nothing any more.
      if All_OK
        and then Stabbypossum_FS.Exists_Under
          (Base, Stabbypossum_Policy_Flags.Table (Base))
      then
         Ada.Directories.Delete_Tree (Stabbypossum_Policy_Flags.Table (Base));
      end if;
      return All_OK;
   exception
      when others =>
         return False;
   end Migrate;

end Stabbypossum_Remote_Policy_Rows;
