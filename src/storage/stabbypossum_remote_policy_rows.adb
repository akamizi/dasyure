with Ada.Directories;

with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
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
         if Reasons.Name (Candidate) = Name then
            Item := Candidate;
            return True;
         end if;
      end loop;
      Item := Reasons.Block;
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
           & Stabbypossum_Log.Field ("applied", "block"),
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
      else
         --  Only a damaged file gets here; Load already said so at ERR.
         --  It was most likely a block, and freeing it would let the
         --  account through unnoticed.
         Rule := Reasons.Weights (Reasons.Block);
      end if;
      return (if Instance then For_Instance (Rule) else Rule);
   end Effective;

   function To_Row (Table : String; Item : Value) return Row is
      Result : Row;
      Per    : Period;
      Known  : Reasons.Reason;
   begin
      Result.Target := To_Unbounded_String (String_Field (Item, "target"));
      Result.Reason := To_Unbounded_String (String_Field (Item, "reason"));
      Result.Origin := To_Unbounded_String (String_Field (Item, "origin"));
      Result.Resurrected := Boolean_Field (Item, "resurrected");
      Result.Created := Natural_Field (Item, "created");
      Result.Changed := Natural_Field (Item, "changed");
      if Has_Field (Item, "maximum") then
         if Parse_Period (String_Field (Item, "period"), Per) then
            Result.Has_Values := True;
            Result.Values :=
              (Latency => Natural'Min
                 (Natural_Field (Item, "latency"), Max_Latency_Seconds),
               Maximum => Natural'Min
                 (Natural_Field (Item, "maximum"), Max_Count),
               Per     => Per);
         else
            Log_Unreadable (Table, To_String (Result.Target), "bad-period");
         end if;
      elsif not Parse_Reason (To_String (Result.Reason), Known) then
         Log_Unreadable (Table, To_String (Result.Target), "unknown-reason");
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
         Item := To_Row (Table, Data);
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
      Set_Field (Data, "reason", To_String (Item.Reason));
      Set_Field (Data, "origin", To_String (Item.Origin));
      Set_Field (Data, "resurrected", Item.Resurrected);
      Set_Field (Data, "created", Item.Created);
      Set_Field (Data, "changed", Item.Changed);
      if Item.Has_Values then
         Set_Field (Data, "latency", Item.Values.Latency);
         Set_Field (Data, "maximum", Item.Values.Maximum);
         Set_Field (Data, "period", Period_Name (Item.Values.Per));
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

end Stabbypossum_Remote_Policy_Rows;
