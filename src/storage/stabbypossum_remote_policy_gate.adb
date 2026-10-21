with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Stabbypossum_Account_Tarpit;
with Stabbypossum_Dead_Instances;
with Stabbypossum_FS;
with Stabbypossum_Instance_Auto_Block;
with Stabbypossum_Instance_Reputation;
with Stabbypossum_Log;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Storage;
with Stabbypossum_Tarpit_Policy;

package body Stabbypossum_Remote_Policy_Gate is

   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;
   use Stabbypossum_Remote_Policy;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
   use type Stabbypossum_FS.Bounded_Read_Status;
   package Rows renames Stabbypossum_Remote_Policy_Rows;
   package Helpers renames Stabbypossum_Spool_Envelope_Helpers;

   Micro : constant := 1_000_000;

   --  One rule and the counter it is counted on.
   type Applied is record
      Present : Boolean := False;
      Rule    : Limit;
      Counter : Unbounded_String;
   end record;

   type Party is record
      Inbound  : Boolean := False;
      Instance : Applied;
      Account  : Applied;
      --  The Bayesian score and the unanswered follow, in seconds from
      --  the moment the payload entered the spool.
      Extra    : Natural := 0;
   end record;

   function Without_Fragment (URL : String) return String is
      Hash : constant Natural := Ada.Strings.Fixed.Index (URL, "#");
   begin
      return (if Hash = 0 then URL else URL (URL'First .. Hash - 1));
   end Without_Fragment;

   function Seconds (Micros : Long_Long_Integer) return Natural is
     (if Micros <= 0 then 0
      elsif Micros / Micro >= Long_Long_Integer (Natural'Last)
      then Natural'Last
      else Natural (Micros / Micro));

   function Find
     (Base, Table, Target : String;
      Instance            : Boolean;
      Counter             : String) return Applied
   is
      Item : Rows.Row;
   begin
      if Target /= "" and then Rows.Find (Base, Table, Target, Item) then
         return (Present => True,
                 Rule    => Rows.Effective (Item, Instance),
                 Counter => To_Unbounded_String (Counter));
      end if;
      return (others => <>);
   end Find;

   --  The Bayesian score and the opaque hold, as the sanitizer used to
   --  ask them at tmp, and the account's own hold if it left a follow
   --  of ours unanswered.
   function Old_Holds
     (Config : Stabbypossum_Server_Config.Server_Config;
      Base, Host, Key_ID : String;
      Waited : Natural) return Natural
   is
      Account_Hold : constant Natural :=
        Stabbypossum_Account_Tarpit.Remaining_Seconds (Base, Key_ID);
      Account_Total : constant Natural :=
        (if Account_Hold = 0 then 0
         elsif Account_Hold > Natural'Last - Waited then Natural'Last
         else Waited + Account_Hold);
   begin
      if Host = "" then
         return Account_Total;
      end if;
      declare
         Opaque : constant Boolean :=
           Stabbypossum_Instance_Auto_Block.Is_Opaque (Base, Host);
         Standing : constant Stabbypossum_Tarpit_Policy.Sender_Standing :=
           Stabbypossum_Instance_Reputation.Standing
             (Base, Host, Stabbypossum_Storage.Local_User_Count (Config),
              Opaque => Opaque);
      begin
         return Natural'Max
           (Stabbypossum_Tarpit_Policy.Next_Delay_Seconds
              (Standing => Standing, Held_For_Seconds => 0),
            Account_Total);
      end;
   exception
      when others =>
         return Account_Total;
   end Old_Holds;

   function Who
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Kind       : Helpers.Job_Kind;
      Source     : Helpers.Envelope_Source;
      UID        : String;
      Key_ID     : String;
      Data       : Value;
      Waited     : Natural) return Party
   is
      Base   : constant String := To_String (Config.Basedir);
      Result : Party;
   begin
      if Kind = Helpers.Input_Job
        and then Source in Helpers.ActivityPub_HTTP_Source
                         | Helpers.ActivityPub_Derived_Source
      then
         declare
            Message : constant Value := Object_Field (Data, "message");
            Sender  : constant String :=
              (if Key_ID /= "" then Without_Fragment (Key_ID)
               else String_Field (Message, "actor"));
            Host    : constant String :=
              Stabbypossum_Dead_Instances.Host_Of (Sender);
         begin
            Result.Inbound := True;
            if Source = Helpers.ActivityPub_HTTP_Source then
               Result.Instance := Find
                 (Base, Rows.Instance_Table (Base), Host, True,
                  "instance " & Host);
               Result.Extra := Old_Holds (Config, Base, Host, Key_ID, Waited);
            end if;
            if UID /= "" then
               Result.Account := Find
                 (Base, Rows.User_Table (Base, UID), Sender, False,
                  "user " & UID & " " & Sender);
            end if;
         end;
      elsif Kind = Helpers.Output_Job then
         declare
            Target : constant String := String_Field (Data, "target_actor");
            Host   : constant String :=
              Stabbypossum_Dead_Instances.Host_Of
                (if Target /= "" then Target
                 else String_Field (Data, "inbox"));
         begin
            Result.Instance := Find
              (Base, Rows.Instance_Table (Base), Host, True, "");
            if UID /= "" then
               Result.Account := Find
                 (Base, Rows.User_Table (Base, UID), Target, False, "");
            end if;
         end;
      end if;
      return Result;
   end Who;

   function Combined (Item : Party) return Limit is
      Rule : Limit := No_Penalty;
   begin
      if Item.Instance.Present then
         Rule := Harsher (Rule, Item.Instance.Rule);
      end if;
      if Item.Account.Present then
         Rule := Harsher (Rule, Item.Account.Rule);
      end if;
      Rule.Latency := Natural'Min
        (Max_Latency_Seconds, Natural'Max (Rule.Latency, Item.Extra));
      return Rule;
   end Combined;

   function Is_Social (Data : Value) return Boolean is
      Message : constant Value := Object_Field (Data, "message");
      Object  : constant Value := Object_Field (Message, "object");
   begin
      return Is_Social_Graph
        (String_Field (Message, "type"), String_Field (Object, "type"));
   end Is_Social;

   procedure Log_Gate_Failure (Stage, Applied_Action : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "remote.policy",
         Event   => "gate-failed",
         Reason  => "exception",
         File    => "src/storage/stabbypossum_remote_policy_gate.adb",
         Line    => 1,
         Site    => "xulf-2e7a4c91-5f38-4b6d-8a10-c93e6b4d7f25",
         Extra   =>
           Stabbypossum_Log.Field ("stage", Stage)
           & Stabbypossum_Log.Field ("applied", Applied_Action)
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "stage,applied,retry");
   end Log_Gate_Failure;

   function At_Validation
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Kind       : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Source     : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      UID        : String;
      Key_ID     : String;
      Data       : Stabbypossum_JSON.Value;
      Created_Us : Long_Long_Integer;
      Now_Us     : Long_Long_Integer) return Verdict
   is
      Waited : constant Natural := Seconds (Now_Us - Created_Us);
      Item   : constant Party :=
        Who (Config, Kind, Source, UID, Key_ID, Data, Waited);
      Rule   : constant Limit := Combined (Item);
      Action : constant Gate_Action :=
        At_Validation (Item.Inbound, Rule, Is_Social (Data), Waited);
   begin
      return (Action   => Action,
              Until_Us => Created_Us + Long_Long_Integer (Rule.Latency) * Micro);
   exception
      when others =>
         --  Held and asked again in a minute, rather than let through
         --  unasked.
         Log_Gate_Failure ("validation", "hold");
         return (Action => Hold, Until_Us => Now_Us + 60 * Micro);
   end At_Validation;

   --  The counts.  One file per counter, the second of every message
   --  let through in the last month, one to a line.

   Max_Count_Bytes : constant := 1_048_576;

   function Count_Path (Base, Counter : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "policy-count"),
         GNAT.MD5.Digest (Counter)));

   type Window_Count is record
      Inside : Natural := 0;
      Oldest : Natural := Natural'Last;
   end record;

   --  Reads the seconds still worth keeping, and counts those inside the
   --  window.
   procedure Read_Count
     (Base, Counter : String;
      Now, Window   : Natural;
      Kept          : out Unbounded_String;
      Count         : out Window_Count)
   is
      Raw    : Unbounded_String;
      Status : Stabbypossum_FS.Bounded_Read_Status;
      Text   : Unbounded_String;
      Line_Start : Positive := 1;
      Keep_From  : constant Natural :=
        (if Now > Max_Latency_Seconds then Now - Max_Latency_Seconds else 0);
      From       : constant Natural := (if Now > Window then Now - Window else 0);
   begin
      Kept := Null_Unbounded_String;
      Count := (others => <>);
      if not Stabbypossum_FS.Exists_Under (Base, Count_Path (Base, Counter))
      then
         return;
      end if;
      Stabbypossum_FS.Read_Exact_File_Under
        (Base, Count_Path (Base, Counter), Max_Count_Bytes, Raw, Status);
      if Status /= Stabbypossum_FS.Read_Succeeded then
         return;
      end if;
      Text := Raw & ASCII.LF;
      for Index in 1 .. Length (Text) loop
         if Element (Text, Index) = ASCII.LF then
            declare
               Line : constant String := Slice (Text, Line_Start, Index - 1);
               At_Second : Natural := 0;
            begin
               if Line /= "" then
                  At_Second := Natural'Value (Line);
                  if At_Second >= Keep_From then
                     Append (Kept, Line & ASCII.LF);
                  end if;
                  if At_Second >= From then
                     Count.Inside := Count.Inside + 1;
                     Count.Oldest := Natural'Min (Count.Oldest, At_Second);
                  end if;
               end if;
            exception
               when Constraint_Error =>
                  null;
            end;
            Line_Start := Index + 1;
         end if;
      end loop;
   end Read_Count;

   procedure Log_Count_Failure (Counter : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "remote.policy",
         Event   => "count-not-written",
         Reason  => "write-failed",
         File    => "src/storage/stabbypossum_remote_policy_gate.adb",
         Line    => 1,
         Site    => "xulf-8b3d1f72-6c4e-4a09-9e25-1d7f3a8c5b60",
         Extra   =>
           Stabbypossum_Log.Field ("counter", Counter)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "counter,retry");
   end Log_Count_Failure;

   function At_Rate
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Kind       : Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
      Source     : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
      UID        : String;
      Key_ID     : String;
      Data       : Stabbypossum_JSON.Value;
      Created_Us : Long_Long_Integer;
      Now_Us     : Long_Long_Integer) return Verdict
   is
      Base   : constant String := To_String (Config.Basedir);
      Now    : constant Natural := Seconds (Now_Us);
      Waited : constant Natural := Seconds (Now_Us - Created_Us);
      Item   : constant Party :=
        Who (Config, Kind, Source, UID, Key_ID, Data, Waited);
      Rule   : constant Limit := Combined (Item);
      Over   : Boolean := False;
      --  The second at which every full window has room again.
      Room_At : Natural := Now;

      Instance_Kept, Account_Kept : Unbounded_String;

      --  Each rule against its own counter: the harsher wins number by
      --  number, and a counter is a number of its own.
      procedure Ask (One : Applied; Kept : out Unbounded_String) is
         Count : Window_Count;
      begin
         Kept := Null_Unbounded_String;
         if not One.Present or else One.Rule.Maximum >= Max_Count then
            return;
         end if;
         Read_Count
           (Base, To_String (One.Counter), Now,
            Period_Seconds (One.Rule.Per), Kept, Count);
         if Over_Maximum (One.Rule, Count.Inside) then
            Over := True;
            if Count.Oldest /= Natural'Last then
               Room_At := Natural'Max
                 (Room_At, Count.Oldest + Period_Seconds (One.Rule.Per));
            end if;
         end if;
      end Ask;

      procedure Note (One : Applied; Kept : Unbounded_String) is
         Counter : constant String := To_String (One.Counter);
      begin
         if not One.Present or else One.Rule.Maximum >= Max_Count then
            return;
         end if;
         if not
           (Stabbypossum_FS.Create_Path_Under
              (Base, Ada.Directories.Compose (Base, "policy-count"))
            and then Stabbypossum_FS.Write_Text_File_Under
              (Base, Count_Path (Base, Counter),
               To_String (Kept)
               & Ada.Strings.Fixed.Trim (Natural'Image (Now), Ada.Strings.Both)
               & ASCII.LF))
         then
            Log_Count_Failure (Counter);
         end if;
      end Note;

      Action : Gate_Action;
   begin
      Ask (Item.Instance, Instance_Kept);
      Ask (Item.Account, Account_Kept);
      Action := At_Rate (Rule, Waited, Over);
      if Action = Pass then
         Note (Item.Instance, Instance_Kept);
         Note (Item.Account, Account_Kept);
      end if;
      return (Action   => Action,
              Until_Us => Long_Long_Integer (Natural'Max (Room_At, Now + 1))
                            * Micro);
   exception
      when others =>
         --  Asked again in a minute rather than let through unasked.
         Log_Gate_Failure ("rate", "hold");
         return (Action => Hold, Until_Us => Now_Us + 60 * Micro);
   end At_Rate;

end Stabbypossum_Remote_Policy_Gate;
