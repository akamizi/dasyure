with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Stabbypossum_Dead_Instances;
with Stabbypossum_FS;
with Stabbypossum_Instance_Reputation;
with Stabbypossum_Log;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Storage;
with Stabbypossum_Tarpit_Policy;

package body Stabbypossum_Remote_Policy_Gate is

   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;
   use type Stabbypossum_JSON.Value_Kind;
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
      Instance : Applied;
      Account  : Applied;
      --  The Bayesian score, in seconds from the moment the payload
      --  entered the spool.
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

   --  The Bayesian score on the sender's instance: it holds only where
   --  it is harsher than the rows, which Combined sees to.
   function Bayesian_Hold
     (Config : Stabbypossum_Server_Config.Server_Config;
      Base, Host : String) return Natural is
   begin
      if Host = "" then
         return 0;
      end if;
      return Stabbypossum_Tarpit_Policy.Next_Delay_Seconds
        (Standing => Stabbypossum_Instance_Reputation.Standing
           (Base, Host, Stabbypossum_Storage.Local_User_Count (Config),
            Opaque => False),
         Held_For_Seconds => 0);
   exception
      when others =>
         return 0;
   end Bayesian_Hold;

   --  What we send: the flags hold only what comes in, and what we send
   --  goes at once.  Only None stops it: on the target's instance it is
   --  defederation, on the target by the author a block that severs both
   --  ways.  Any other row is not asked.
   function Going_Out (Base, UID, Target, Host : String) return Party is
      Result : Party;
   begin
      Result.Instance := Find
        (Base, Rows.Instance_Table (Base), Host, True, "to instance " & Host);
      if Result.Instance.Present and then not Is_Block (Result.Instance.Rule)
      then
         Result.Instance := (others => <>);
      end if;
      if UID /= "" then
         Result.Account := Find
           (Base, Rows.User_Table (Base, UID), Target, False,
            "to user " & UID & " " & Target);
         if Result.Account.Present and then not Is_Block (Result.Account.Rule)
         then
            Result.Account := (others => <>);
         end if;
      end if;
      return Result;
   end Going_Out;

   --  The account's row counts where its instance has none, or where it
   --  is a block; otherwise the instance's numbers hold, and the
   --  account's counter is not asked either.
   function Prevailing_Party (Item : Party) return Party is
     (if Item.Instance.Present and then Item.Account.Present
        and then not Is_Block (Item.Account.Rule)
      then (Item with delta Account => (others => <>))
      else Item);

   function Who
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Kind       : Helpers.Job_Kind;
      Source     : Helpers.Envelope_Source;
      UID        : String;
      Key_ID     : String;
      Data       : Value) return Party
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
            --  Every partition of a user -- the system user federated
            --  included -- holds by the instance's rows and by the user's
            --  own row on the sender; the shared-inbox job only routes, and
            --  keeps of the instance's rows only a block, which nobody's
            --  partition would let through (doc/federated-user.md).
            --  Each partition counts the instance's maximum on its own:
            --  "10 a day" from an instance is ten for every user, as each
            --  user has a rate of its own.
            Result.Instance := Find
              (Base, Rows.Instance_Table (Base), Host, True,
               "instance " & Host & (if UID = "" then "" else " " & UID));
            if UID /= "" then
               Result.Extra := Bayesian_Hold (Config, Base, Host);
               --  The federated user has no rows of its own; an author
               --  purged by the instance or the administrator is refused
               --  in every partition by the validator
               --  (Stabbypossum_Purge.Covers).
               if UID /= Stabbypossum_Storage.Federated_UID then
                  Result.Account := Find
                    (Base, Rows.User_Table (Base, UID), Sender, False,
                     "user " & UID & " " & Sender);
               end if;
            elsif Result.Instance.Present
              and then not Is_Block (Result.Instance.Rule)
            then
               Result.Instance := (others => <>);
            end if;
         end;
      elsif Kind = Helpers.Output_Job then
         declare
            Target : constant String := String_Field (Data, "target_actor");
         begin
            Result := Going_Out
              (Base, UID, Target,
               Stabbypossum_Dead_Instances.Host_Of
                 (if Target /= "" then Target
                  else String_Field (Data, "inbox")));
         end;
      end if;
      return Prevailing_Party (Result);
   end Who;

   function Combined (Item : Party) return Limit is
      Rule : Limit :=
        Prevailing
          (Has_Instance => Item.Instance.Present,
           Instance     => Item.Instance.Rule,
           Has_Account  => Item.Account.Present,
           Account      => Item.Account.Rule);
   begin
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

   function Rate_Mark (Data : Value) return Value is
     (Object_Field (Data, "rate"));

   function Rate_Counted (Data : Value) return Boolean is
     (Boolean_Field (Rate_Mark (Data), "counted"));

   --  0 when the payload carries no mark.
   function Rate_Since_Us (Data : Value) return Long_Long_Integer is
      Text : constant String := String_Field (Rate_Mark (Data), "since_us");
   begin
      return (if Text = "" then 0 else Long_Long_Integer'Value (Text));
   exception
      when Constraint_Error =>
         return 0;
   end Rate_Since_Us;

   procedure Set_Mark (Data : in out Value; Name : String; Field : Value) is
      Mark : Value :=
        (if Kind (Rate_Mark (Data)) = Object_Value then Rate_Mark (Data)
         else Create_Object);
   begin
      Set_Field (Mark, Name, Field);
      Set_Field (Data, "rate", Mark);
   end Set_Mark;

   procedure Mark_Rate_Since (Data : in out Value; Now_Us : Long_Long_Integer) is
   begin
      if Rate_Since_Us (Data) = 0 then
         Set_Mark
           (Data, "since_us",
            Create (Ada.Strings.Fixed.Trim
                      (Long_Long_Integer'Image (Now_Us), Ada.Strings.Both)));
      end if;
   end Mark_Rate_Since;

   procedure Mark_Counted (Data : in out Value) is
   begin
      Set_Mark (Data, "counted", Create (True));
   end Mark_Counted;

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
        Who (Config, Kind, Source, UID, Key_ID, Data);
      Rule   : constant Limit := Combined (Item);
      Action : constant Gate_Action :=
        At_Validation (Rule, Is_Social (Data), Waited, Rate_Counted (Data));
   begin
      return (Action   => Action,
              Until_Us => Created_Us + Long_Long_Integer (Rule.Latency) * Micro,
              others   => <>);
   exception
      when others =>
         --  Held and asked again in a minute, rather than let through
         --  unasked.
         Log_Gate_Failure ("validation", "hold");
         return (Action => Hold, Until_Us => Now_Us + 60 * Micro,
                 others => <>);
   end At_Validation;

   function Outbound_Rule
     (Config        : Stabbypossum_Server_Config.Server_Config;
      UID           : String;
      Actor         : String;
      With_Instance : Boolean := True) return Limit
   is
      Item : Party :=
        Going_Out
          (To_String (Config.Basedir), UID, Actor,
           Stabbypossum_Dead_Instances.Host_Of (Actor));
   begin
      if not With_Instance then
         Item.Instance := (others => <>);
      end if;
      return Combined (Prevailing_Party (Item));
   exception
      when others =>
         --  Kept back rather than let through unasked: the spool asks
         --  again.
         Log_Gate_Failure ("outbound", "spool");
         return (Latency => 1, Maximum => Max_Count, Per => Per_Day,
                 Expiry => Default_Expiry_Seconds);
   end Outbound_Rule;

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
      Item   : constant Party :=
        Who (Config, Kind, Source, UID, Key_ID, Data);
      Rule   : constant Limit := Combined (Item);
      --  When it came to rate: the mark validation left, or for a payload
      --  from before the mark, the end of its latency, which it waited
      --  out before rate saw it.
      Since_Us : constant Long_Long_Integer :=
        (if Rate_Since_Us (Data) > 0 then Rate_Since_Us (Data)
         else Created_Us + Long_Long_Integer (Rule.Latency) * Micro);
      In_Rate : constant Natural := Seconds (Now_Us - Since_Us);
      Latency_Over_Us : constant Long_Long_Integer :=
        Created_Us + Long_Long_Integer (Rule.Latency) * Micro;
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
      --  What we send is held by nothing but a block: no count, no wait
      --  and no expiry, however long an older release kept it here.
      if Kind = Helpers.Output_Job and then Rule = No_Penalty then
         return (Action => Pass, Until_Us => Created_Us, others => <>);
      end if;
      Ask (Item.Instance, Instance_Kept);
      Ask (Item.Account, Account_Kept);
      Action := At_Rate (Rule, In_Rate, Over);
      if Action = Pass then
         Note (Item.Instance, Instance_Kept);
         Note (Item.Account, Account_Kept);
      end if;
      declare
         --  Asked again when there is room, or when it expires if that
         --  comes first: then it goes to terminal, and rate empties
         --  itself without a sweep of its own.
         Expires_At : constant Natural := Seconds (Since_Us) + Rule.Expiry;
         --  The spool files rate by the minute.  A time inside the
         --  minute the payload is filed under names that same folder,
         --  and a move onto itself fails: it waits for the next minute.
         Wake : constant Natural :=
           Natural'Max (Natural'Min (Room_At, Expires_At), Now + 1);
      begin
         if Action = Pass then
            --  Counted: what is left of its latency is waited in tarpit.
            return (Action => Pass, Until_Us => Latency_Over_Us,
                    others => <>);
         end if;
         return (Action   => Action,
                 Until_Us => Long_Long_Integer ((Wake + 59) / 60 * 60)
                               * Micro,
                 Expired  => Action = Stop and then not Is_Block (Rule),
                 Waited_S => In_Rate,
                 Expiry_S => Rule.Expiry);
      end;
   exception
      when others =>
         --  Asked again in a minute rather than let through unasked.
         Log_Gate_Failure ("rate", "hold");
         return (Action => Hold, Until_Us => Now_Us + 60 * Micro,
                 others => <>);
   end At_Rate;

end Stabbypossum_Remote_Policy_Gate;
