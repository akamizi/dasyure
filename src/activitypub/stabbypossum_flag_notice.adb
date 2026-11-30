with Ada.Calendar;
with Ada.Containers.Vectors;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;

with Stabbypossum_Actor;
with Stabbypossum_Escaping_Helpers;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Policy_Levels;
with Stabbypossum_Queue_Common;
with Stabbypossum_Remote_Policy_Follows;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_URL_Helpers;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Flag_Notice is

   use Stabbypossum_Remote_Policy;

   Here_File : constant String := "src/activitypub/stabbypossum_flag_notice.adb";
   Timeout   : constant Duration := 5.0;
   Application_Rel : constant String :=
     "https://www.w3.org/ns/activitystreams#Application";

   function Image (N : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));

   --  "4 days", "1 day", "96 hours" would read worse than "4 days": a
   --  whole number of days is said in days.
   function Span (Seconds : Natural) return String is
      Day  : constant := 24 * 60 * 60;
      Hour : constant := 60 * 60;
   begin
      if Seconds >= Day and then Seconds mod Day = 0 then
         return Image (Seconds / Day)
           & (if Seconds = Day then " day" else " days");
      elsif Seconds >= Hour then
         return Image (Seconds / Hour)
           & (if Seconds / Hour = 1 then " hour" else " hours");
      end if;
      return Image (Natural'Max (1, Seconds / 60))
        & (if Seconds / 60 <= 1 then " minute" else " minutes");
   end Span;

   function Period_Word (Per : Period) return String is
     (case Per is
        when Per_Hour  => "an hour",
        when Per_Day   => "a day",
        when Per_Week  => "a week",
        when Per_Month => "a month");

   --  The clauses after "this means": the wait, the maximum, the expiry,
   --  each only when the rule has it.  Mine/Theirs name the two sides.
   function Clauses
     (Rule   : Limit;
      Wait   : String;
      Count  : String;
      Reach  : String) return String
   is
      Result : Unbounded_String;

      procedure Add (Part : String) is
      begin
         if Length (Result) > 0 then
            Append (Result, "; ");
         end if;
         Append (Result, Part);
      end Add;
   begin
      if Rule.Latency > 0 then
         Add (Wait & " " & Span (Rule.Latency));
      end if;
      if Rule.Maximum < Max_Count then
         Add ("at most " & Image (Rule.Maximum) & " " & Count & " "
              & Period_Word (Rule.Per) & " " & Reach
              & ", the others wait their turn");
         Add (if Rule.Expiry > 0
              then "a message that cannot get through within "
                & Span (Rule.Expiry) & " is dropped"
              else "a message over that is dropped at once");
      end if;
      if Length (Result) = 0 then
         return "nothing is slowed down for now";
      end if;
      return To_String (Result);
   end Clauses;

   function Account_Text
     (Target  : String;
      Flagger : String;
      Here    : String;
      Flag    : String;
      Rule    : Limit) return String
   is
      Opening : constant String :=
        Target & " This is an automatic notice from " & Flagger
        & ". I have flagged your account as """ & Flag & """. On " & Here
        & " this means";
   begin
      if Is_Block (Rule) then
         return Opening
           & " that nothing you send me reaches me anymore, and nothing of"
           & " mine reaches you. The follows between us have been removed."
           & " This concerns only you and me.";
      end if;
      return Opening & ": "
        & Clauses
            (Rule,
             Wait  => "what you send me, and what I send you, waits",
             Count => "of your messages",
             Reach => "reach me")
        & ". Nothing is refused: it is slowed down. This concerns only you"
        & " and me.";
   end Account_Text;

   function Instance_Text
     (Here : String;
      Host : String;
      Flag : String;
      Rule : Limit) return String
   is
      Opening : constant String :=
        "Automatic report from " & Here & ". Its administrator has flagged"
        & " the whole instance " & Host & " as """ & Flag & """.";
   begin
      if Is_Block (Rule) then
         return Opening
           & " From now on nothing from your instance reaches ours, and"
           & " nothing of ours reaches yours. The follows between our users"
           & " have been removed. This is a notice, not a request for action.";
      end if;
      return Opening & " From now on: "
        & Clauses
            (Rule,
             Wait  => "what your users send to ours waits",
             Count => "messages",
             Reach => "get through")
        & ". This is a notice, not a request for action.";
   end Instance_Text;

   --  A fresh path segment, the microseconds since 1970.
   function Stamp return String is
      use type Ada.Calendar.Time;
      Elapsed : constant Duration :=
        Ada.Calendar.Clock - Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      --  Whole seconds first: the microseconds since 1970 do not fit in
      --  a Duration.
      Whole : constant Long_Long_Integer := Long_Long_Integer (Elapsed - 0.5);
      Micro : constant Long_Long_Integer :=
        Long_Long_Integer ((Elapsed - Duration (Whole)) * 1_000_000);
   begin
      return Ada.Strings.Fixed.Trim
        (Long_Long_Integer'Image (Whole * 1_000_000 + Micro),
         Ada.Strings.Both);
   end Stamp;

   function Host_Of (URL : String) return String
     renames Stabbypossum_URL_Helpers.Hostname_From_URL;

   procedure Log
     (Event, Reason, Target : String;
      Status                : Integer := 0;
      Error                 : Boolean := False;
      Warn                  : Boolean := False)
   is
      Extra : constant String :=
        Stabbypossum_Log.Field ("target", Target)
        & Stabbypossum_Log.Field ("status", Status)
        & Stabbypossum_Log.Field ("retry", "false");
   begin
      if Warn then
         Stabbypossum_Log.Warn_XULF
           (Context => "flag.notice", Event => Event, Reason => Reason,
            File => Here_File, Line => 3, Extra => Extra,
            Required_Fields => "target,status,retry");
      elsif Error then
         Stabbypossum_Log.Error_XULF
           (Context => "flag.notice", Event => Event, Reason => Reason,
            File => Here_File, Line => 1, Extra => Extra,
            Required_Fields => "target,status,retry");
      else
         Stabbypossum_Log.Info_XULF
           (Context => "flag.notice", Event => Event, Reason => Reason,
            File => Here_File, Line => 2, Extra => Extra,
            Required_Fields => "target,status,retry");
      end if;
   end Log;

   function Tell_Account
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Flag   : String;
      Rule   : Limit) return Boolean
   is
   begin
      declare
         Actor_Object : Stabbypossum_JSON.Value;
         Known : constant Boolean :=
           Stabbypossum_S2S_HTTP.Actor_Request (Config, User, Actor, Actor_Object)
             in 200 .. 299;
         Name : constant String :=
           (if Known then String_Field (Actor_Object, "preferredUsername") else "");
         Handle : constant String :=
           (if Name /= "" then "@" & Name & "@" & Host_Of (Actor) else Actor);
         Flagger : constant String :=
           "@" & To_String (User.UID) & "@" & To_String (Config.Host);
         Text : constant String :=
           Account_Text (Handle, Flagger, To_String (Config.Host), Flag, Rule);
         Inbox : constant String :=
           Stabbypossum_S2S_HTTP.Get_Actor_Inbox (Config, User, Actor, False);
         Now : constant String := Stabbypossum_Queue_Common.ISO_UTC_Now;
         Note_ID : constant String := To_String (User.Actor) & "/p/" & Stamp;
         Note    : Stabbypossum_JSON.Value := Create_Object;
         Activity : Stabbypossum_JSON.Value := Create_Object;
         Mention : Stabbypossum_JSON.Value := Create_Object;
         To_List : Stabbypossum_JSON.Value := Create_Array;
         Tags    : Stabbypossum_JSON.Value := Create_Array;
      begin
         if Inbox = "" then
            Log ("not-sent", "no-inbox", Actor, Error => True);
            return False;
         end if;
         Append (To_List, Create (Actor));
         Set_Field (Mention, "type", "Mention");
         Set_Field (Mention, "href", Actor);
         Set_Field (Mention, "name", Handle);
         Append (Tags, Mention);
         Set_Field (Note, "@context", "https://www.w3.org/ns/activitystreams");
         Set_Field (Note, "id", Note_ID);
         Set_Field (Note, "type", "Note");
         Set_Field (Note, "attributedTo", To_String (User.Actor));
         Set_Field (Note, "published", Now);
         Set_Field (Note, "to", To_List);
         Set_Field (Note, "cc", Create_Array);
         Set_Field (Note, "tag", Tags);
         Set_Field
           (Note, "content",
            "<p>" & Stabbypossum_Escaping_Helpers.UI_HTML_String (Text) & "</p>");
         Set_Field (Activity, "@context", "https://www.w3.org/ns/activitystreams");
         Set_Field (Activity, "id", Note_ID & "/activity");
         Set_Field (Activity, "type", "Create");
         Set_Field (Activity, "actor", To_String (User.Actor));
         Set_Field (Activity, "published", Now);
         Set_Field (Activity, "to", To_List);
         Set_Field (Activity, "cc", Create_Array);
         Set_Field (Activity, "object", Note);
         --  Kept, so the note answers when their side fetches it.
         if not Stabbypossum_Storage.Add_Object (Config, Note_ID, Note) then
            Log ("note-not-stored", "add-object-failed", Actor, Error => True);
         end if;
         declare
            Result : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
              Stabbypossum_S2S_HTTP.Signed_Request
                (Config, User, "POST", Inbox, Write (Activity), Timeout);
         begin
            if Result.Status in 200 .. 299 then
               Log ("told", "account-flagged", Actor, Result.Status);
               return True;
            end if;
            --  Their server refused it or could not be reached: the
            --  peer's side, at WARN (an exception of ours stays ERROR).
            Log ("not-delivered", "refused-or-unreachable", Actor, Result.Status,
                 Warn => True);
            return False;
         end;
      end;
   exception
      when others =>
         Log ("not-sent", "exception", Actor, Error => True);
         return False;
   end Tell_Account;

   --  The scheme and authority to ask: the address the admin typed when
   --  it has one, "https://host" otherwise.
   function Base_For (Host : String) return String is
     (if Ada.Strings.Fixed.Index (Host, "://") > 0 then
        (declare
           Slash : constant Natural :=
             Ada.Strings.Fixed.Index
               (Host, "/", Ada.Strings.Fixed.Index (Host, "://") + 3);
         begin
           (if Slash = 0 then Host else Host (Host'First .. Slash - 1)))
      else "https://" & Host);

   --  Someone of theirs a report can name: the instance actor, by the
   --  nodeinfo link FEP-2677 gives it, by WebFinger acct:host@host, or at
   --  /actor; else the first of the staff their nodeinfo names.  Unsure
   --  is True when some answer was 408, 429 or 5xx: a server that is
   --  there but busy said nothing about who is there, and an empty result
   --  is then no proof that nobody is.  No answer at all is one: nobody.
   function Find_Target
     (Config : Stabbypossum_Server_Config.Server_Config;
      Signer : Stabbypossum_Storage.User;
      Base   : String;
      Unsure : out Boolean) return String
   is
      Host : constant String := Host_Of (Base);
      Data : Stabbypossum_JSON.Value;
      Node_Links : Stabbypossum_JSON.Value := Create_Array;

      --  A timeout comes back as 408, whether theirs or ours.
      procedure Note (Status : Integer) is
      begin
         Unsure := Unsure or else Status in 408 | 429 or else Status >= 500;
      end Note;

      function Answers (Actor : String) return Boolean is
         Status : Integer;
      begin
         if Actor = "" then
            return False;
         end if;
         Status := Stabbypossum_S2S_HTTP.Actor_Request (Config, Signer, Actor, Data);
         Note (Status);
         return Status in 200 .. 299;
      end Answers;

      Reached : Boolean := False;

      function Fetch (URL : String; Value : out Stabbypossum_JSON.Value)
        return Boolean
      is
         Result : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
           Stabbypossum_S2S_HTTP.Plain_Get_JSON (URL, Timeout => Timeout);
      begin
         Value := Create_Null;
         Reached := Reached or else Result.Status > 0;
         Note (Result.Status);
         if Result.Status not in 200 .. 299 then
            return False;
         end if;
         Value := Read (To_String (Result.Payload));
         return Kind (Value) = Object_Value;
      exception
         when others =>
            return False;
      end Fetch;

      Discovery : Stabbypossum_JSON.Value;
   begin
      Unsure := False;
      if Fetch (Base & "/.well-known/nodeinfo", Discovery)
        and then Kind (Field (Discovery, "links")) = Array_Value
      then
         Node_Links := Field (Discovery, "links");
         for Index in 1 .. Length (Node_Links) loop
            declare
               Link : constant Stabbypossum_JSON.Value := Get (Node_Links, Index);
            begin
               if String_Field (Link, "rel") = Application_Rel
                 and then Answers (String_Field (Link, "href"))
               then
                  return String_Field (Link, "href");
               end if;
            end;
         end loop;
      end if;
      --  No answer at all, not even an error page: nobody is there to
      --  name, and asking again three more ways would only hold the page.
      if not Reached then
         return "";
      end if;

      declare
         Found  : Stabbypossum_Storage.Text;
         WF_UID : Stabbypossum_Storage.Text;
         Status : constant Integer :=
           Stabbypossum_S2S_HTTP.Webfinger_Request_Signed
             (Config, Signer, Host & "@" & Host, Found, WF_UID);
      begin
         Note (Status);
         if Status in 200 .. 299 and then Answers (To_String (Found)) then
            return To_String (Found);
         end if;
      end;

      if Answers (Base & "/actor")
        and then String_Field (Data, "type") in "Application" | "Service"
      then
         return Base & "/actor";
      end if;

      for Index in 1 .. Length (Node_Links) loop
         declare
            Link : constant Stabbypossum_JSON.Value := Get (Node_Links, Index);
            Node : Stabbypossum_JSON.Value;
         begin
            if Ada.Strings.Fixed.Index (String_Field (Link, "rel"), "nodeinfo") > 0
              and then Fetch (String_Field (Link, "href"), Node)
            then
               declare
                  Staff : constant Stabbypossum_JSON.Value :=
                    Field (Field (Node, "metadata"), "staffAccounts");
               begin
                  if Kind (Staff) = Array_Value then
                     for S in 1 .. Length (Staff) loop
                        if Kind (Get (Staff, S)) = String_Value
                          and then Answers (Stabbypossum_JSON.Get (Get (Staff, S)))
                        then
                           return Stabbypossum_JSON.Get (Get (Staff, S));
                        end if;
                     end loop;
                  end if;
               end;
            end if;
         end;
      end loop;
      return "";
   exception
      when others =>
         Unsure := True;
         return "";
   end Find_Target;

   function Report_Instance
     (Config : Stabbypossum_Server_Config.Server_Config;
      Host   : String;
      Flag   : String;
      Rule   : Limit) return Report_Outcome
   is
      Signer : Stabbypossum_Storage.User;
   begin
      --  The instance reports, as Mastodon's does: its Application, else
      --  the relay account, else the administrator.
      if not Stabbypossum_Actor.Application_Signer (Config, Signer)
        and then not Stabbypossum_Storage.Open_User (Config, "relay", Signer)
        and then not Stabbypossum_Storage.Open_User
          (Config, To_String (Config.Admin_Account), Signer)
      then
         Log ("not-sent", "no-signer", Host, Error => True);
         return Not_Delivered;
      end if;
      declare
         Base   : constant String := Base_For (Host);
         Unsure : Boolean;
         Target : constant String := Find_Target (Config, Signer, Base, Unsure);
         Flag_Activity : Stabbypossum_JSON.Value := Create_Object;
         Objects : Stabbypossum_JSON.Value := Create_Array;
      begin
         if Target = "" and then Unsure then
            --  Their server is busy, which is theirs to mend, as a 5xx
            --  is on any delivery: a warning, and the flag stays as set.
            Log ("not-delivered", "their-server-did-not-answer", Host,
                 Warn => True);
            return Not_Delivered;
         elsif Target = "" then
            Log ("no-target", "no-instance-actor-nor-admin", Host);
            return No_Target;
         end if;
         Append (Objects, Create (Target));
         Set_Field
           (Flag_Activity, "@context", "https://www.w3.org/ns/activitystreams");
         Set_Field
           (Flag_Activity, "id",
            To_String (Signer.Actor) & "/d/" & Stamp & "/Flag");
         Set_Field (Flag_Activity, "type", "Flag");
         Set_Field (Flag_Activity, "actor", To_String (Signer.Actor));
         Set_Field (Flag_Activity, "object", Objects);
         Set_Field
           (Flag_Activity, "content",
            Instance_Text (To_String (Config.Host), Host_Of (Base), Flag, Rule));
         declare
            Inbox : constant String :=
              Stabbypossum_S2S_HTTP.Get_Actor_Inbox (Config, Signer, Target, True);
            Result : Stabbypossum_S2S_HTTP.HTTP_Result;
         begin
            if Inbox = "" then
               Log ("not-delivered", "no-inbox", Target, Error => True);
               return Not_Delivered;
            end if;
            Result := Stabbypossum_S2S_HTTP.Signed_Request
              (Config, Signer, "POST", Inbox, Write (Flag_Activity), Timeout);
            if Result.Status in 200 .. 299 then
               Log ("reported", "instance-flagged", Target, Result.Status);
               return Reported;
            end if;
            Log ("not-delivered", "refused-or-unreachable", Target,
                 Result.Status, Warn => True);
            return Not_Delivered;
         end;
      end;
   exception
      when others =>
         Log ("not-sent", "exception", Host, Error => True);
         return Not_Delivered;
   end Report_Instance;

   --  One notice, sent away from the page that asked for it.
   type Job_Kind is (Account_Job, Instance_Job);

   task type Job is
      entry Start
        (Kind    : Job_Kind;
         Config  : Stabbypossum_Server_Config.Server_Config;
         User    : Stabbypossum_Storage.User;
         Target  : String;
         Host    : String;
         Flag    : String;
         Rule    : Limit);
   end Job;

   type Job_Access is access Job;
   procedure Free is new Ada.Unchecked_Deallocation (Job, Job_Access);
   package Job_Lists is new Ada.Containers.Vectors (Positive, Job_Access);

   --  A task made by `new` is not reclaimed when it ends: the ended
   --  ones are freed when the next one is kept.
   protected Jobs is
      procedure Keep (One : Job_Access);
   private
      Running : Job_Lists.Vector;
   end Jobs;

   --  An instance nobody can be told about does not speak ActivityPub as
   --  it should: its row becomes the block that says so.
   procedure Mark_Not_ActivityPub
     (Config : Stabbypossum_Server_Config.Server_Config;
      Host   : String)
   is
      package Rows renames Stabbypossum_Remote_Policy_Rows;
      Base  : constant String := To_String (Config.Basedir);
      Table : constant String := Rows.Instance_Table (Base);
      Item  : Rows.Row;
   begin
      if not Rows.Find (Base, Table, Host, Item) then
         Log ("not-marked", "row-gone", Host);
         return;
      end if;
      Item.Level := Stabbypossum_Policy_Levels.None;
      Item.Origin := To_Unbounded_String (Rows.Origin_Protocol_Check);
      Item.Resurrected := False;
      Item.Changed := Rows.Now_Seconds;
      if not Rows.Save (Base, Table, Item) then
         Log ("not-marked", "row-not-written", Host, Error => True);
         return;
      end if;
      Log ("marked", "not-activitypub", Host);
      Stabbypossum_Remote_Policy_Follows.Sever (Config, "", Item);
   end Mark_Not_ActivityPub;

   task body Job is
      My_Kind   : Job_Kind;
      My_Config : Stabbypossum_Server_Config.Server_Config;
      My_User   : Stabbypossum_Storage.User;
      My_Target : Unbounded_String;
      My_Host   : Unbounded_String;
      My_Flag   : Unbounded_String;
      My_Rule   : Limit;
   begin
      accept Start
        (Kind    : Job_Kind;
         Config  : Stabbypossum_Server_Config.Server_Config;
         User    : Stabbypossum_Storage.User;
         Target  : String;
         Host    : String;
         Flag    : String;
         Rule    : Limit)
      do
         My_Kind := Kind;
         My_Config := Config;
         My_User := User;
         My_Target := To_Unbounded_String (Target);
         My_Host := To_Unbounded_String (Host);
         My_Flag := To_Unbounded_String (Flag);
         My_Rule := Rule;
      end Start;
      case My_Kind is
         when Account_Job =>
            declare
               --  Tell_Account logs how it went, at ERR when it did not.
               Told : constant Boolean :=
                 Tell_Account
                   (My_Config, My_User, To_String (My_Target),
                    To_String (My_Flag), My_Rule);
               pragma Unreferenced (Told);
            begin
               null;
            end;
         when Instance_Job =>
            if Report_Instance
              (My_Config, To_String (My_Target), To_String (My_Flag), My_Rule)
              = No_Target
            then
               Mark_Not_ActivityPub (My_Config, To_String (My_Host));
            end if;
      end case;
   exception
      when others =>
         Log ("job-failed", "exception", To_String (My_Target), Error => True);
   end Job;

   protected body Jobs is
      procedure Keep (One : Job_Access) is
         Index : Positive := 1;
      begin
         while Index <= Running.Last_Index loop
            declare
               Gone : Job_Access := Running.Element (Index);
            begin
               if Gone'Terminated then
                  Free (Gone);
                  Running.Delete (Index);
               else
                  Index := Index + 1;
               end if;
            end;
         end loop;
         Running.Append (One);
      end Keep;
   end Jobs;

   procedure Tell_Account_Later
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Flag   : String;
      Rule   : Limit)
   is
      One : constant Job_Access := new Job;
   begin
      One.Start (Account_Job, Config, User, Actor, "", Flag, Rule);
      Jobs.Keep (One);
   end Tell_Account_Later;

   procedure Report_Instance_Later
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Address : String;
      Host    : String;
      Flag    : String;
      Rule    : Limit)
   is
      Nobody : Stabbypossum_Storage.User;
      One    : constant Job_Access := new Job;
   begin
      One.Start (Instance_Job, Config, Nobody, Address, Host, Flag, Rule);
      Jobs.Keep (One);
   end Report_Instance_Later;

end Stabbypossum_Flag_Notice;
