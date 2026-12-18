--  A producer that no longer looks into a timeline before publishing.
--  Existing lets a maintenance delete name an entry by identity only; the
--  local worker finds its copy, takes the authoritative object and keeps
--  the mutation frontier monotonic.  Object lets a counter delta find the
--  live status materialized for its object and take the entry identity
--  from that copy.  Explicit still refuses a different object.  The
--  envelope accepts each form only where it is meaningful.

with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;

with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Durable_Spool.V2;
with Dasyure_Local_Delivery; use Dasyure_Local_Delivery;
with Dasyure_Local_Delivery_Helpers;
with Dasyure_Maildir;
with Dasyure_Maildir_Names;
with Dasyure_Queue;
with Dasyure_Queue_Publisher;
with Dasyure_Sanitization_Helpers;
with Dasyure_Sanitizer_Session;
with Dasyure_Server_Config;
with Dasyure_Spool_Envelope.V2;
with Dasyure_Spool_Envelope_Helpers;
with Dasyure_Spool_Helpers;
with Dasyure_Spool_Validator;
with Dasyure_Spool_V2_Runtime;
with Dasyure_Storage;

procedure Dasyure_Resolution_Selftest is
   use type Ada.Calendar.Time;
   package Names renames Dasyure_Maildir_Names;
   package V2 renames Dasyure_Spool_Envelope.V2;
   package E renames Dasyure_Spool_Envelope_Helpers;
   package Q renames Dasyure_Spool_Helpers;
   package S renames Dasyure_Sanitization_Helpers;

   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_Maildir.Copy_State;
   use type Dasyure_Local_Delivery.Mutation_Operation;
   use type Dasyure_Local_Delivery.Decode_Status;
   use type Dasyure_Local_Delivery.Apply_Status;
   use type Dasyure_Local_Delivery.Resolution_Mode;
   use type Dasyure_Local_Delivery.Live_Count_Status;
   use type Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind;
   use type V2.Envelope_Status;
   use type Dasyure_Sanitizer_Session.Cycle_Status;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Now_Seconds : constant Long_Long_Integer :=
     Long_Long_Integer
       (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock));

   function Key_At (Days_Ago : Natural; Sequence : Natural := 0) return String is
      Micros : constant Long_Long_Integer :=
        (Now_Seconds - Long_Long_Integer (Days_Ago) * 86_400) * 1_000_000
        + Long_Long_Integer (Sequence);
   begin
      return Ada.Strings.Fixed.Tail
        (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Micros),
                                 Ada.Strings.Both),
         16, '0') & "-000";
   end Key_At;

   function Projection_For (ID : String) return Dasyure_JSON.Value is
      P : Dasyure_JSON.Value := Create_Object;
   begin
      Set_Field (P, "id", ID);
      Set_Field (P, "uri", ID);
      Set_Field (P, "content", "resolution test");
      return P;
   end Projection_For;

   function Digest (P : Dasyure_JSON.Value) return String is
     (String'(GNAT.SHA256.Digest (Write (P))));

   function Empty_Object return Dasyure_JSON.Value is (Create_Object);

   function Holds_Any (Projection : Dasyure_JSON.Value) return Boolean is
     (True);

   Config : Dasyure_Server_Config.Server_Config;

   procedure Apply_One
     (Target     : Delivery_Target;
      Operation  : Mutation_Operation;
      Entry_Key  : String;
      Mutation_Key : String;
      Entry_ID   : String;
      Object_ID  : String;
      Revision   : String;
      Projection : Dasyure_JSON.Value;
      Expected   : Apply_Status;
      Label      : String;
      Counter    : Counter_Delta_Kind := No_Counter;
      Counter_Value : String := "";
      Resolution : Resolution_Mode := Explicit_Resolution)
   is
      Mutation : Timeline_Mutation;
      Decode   : Decode_Status;
      Applied  : Apply_Status := Apply_Invalid_Mutation;
   begin
      Create_Mutation
        (Target          => Target,
         Operation       => Operation,
         Entry_Key       => Entry_Key,
         Mutation_Key    => Mutation_Key,
         Entry_ID        => Entry_ID,
         Object_ID       => Object_ID,
         Revision        => Revision,
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode,
         Counter_Kind    => Counter,
         Counter_Value   => Counter_Value,
         Resolution      => Resolution);
      Check (Decode = Decode_OK,
             Label & " decode " & Decode_Status'Image (Decode));
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check (Applied = Expected,
                Label & " apply " & Apply_Status'Image (Applied)
                & " expected " & Apply_Status'Image (Expected));
      end if;
   end Apply_One;

   function User_Maildir (User : Dasyure_Storage.User; Timeline : String)
      return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose
           (To_String (User.Basedir), "maildir-v1"), Timeline));

   function Copies (User : Dasyure_Storage.User; Timeline : String)
      return Dasyure_Maildir.Listing is
     (Dasyure_Maildir.Read (To_String (User.Basedir),
                            User_Maildir (User, Timeline)));

   function Gone_Count
     (User : Dasyure_Storage.User; Timeline : String) return Natural
   is
      List : constant Dasyure_Maildir.Listing := Copies (User, Timeline);
      N    : Natural := 0;
   begin
      for C of List.Copies loop
         if C.State = Dasyure_Maildir.Gone_State then
            N := N + 1;
         end if;
      end loop;
      return N;
   end Gone_Count;

   function Gone_Version
     (User : Dasyure_Storage.User;
      Timeline : String;
      Entry_ID : String;
      Found : out Boolean) return String
   is
      List : constant Dasyure_Maildir.Listing := Copies (User, Timeline);
      Want : constant String := Names.MD5 (Entry_ID);
   begin
      Found := False;
      for C of List.Copies loop
         if C.State = Dasyure_Maildir.Gone_State
           and then To_String (C.Name.Entry_MD5) = Want
         then
            Found := True;
            return To_String (C.Name.Version);
         end if;
      end loop;
      return "";
   end Gone_Version;

   function Gone_Object_Digest
     (User : Dasyure_Storage.User;
      Timeline : String;
      Entry_ID : String;
      Found : out Boolean) return String
   is
      List : constant Dasyure_Maildir.Listing := Copies (User, Timeline);
      Want : constant String := Names.MD5 (Entry_ID);
   begin
      Found := False;
      for C of List.Copies loop
         if C.State = Dasyure_Maildir.Gone_State
           and then To_String (C.Name.Entry_MD5) = Want
         then
            Found := True;
            return To_String (C.Name.Object_MD5);
         end if;
      end loop;
      return "";
   end Gone_Object_Digest;

   function Delivery_Data
     (Operation  : String;
      Resolution : String := "";
      Revision   : String := "";
      Projection : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Counter_Kind : String := "";
      Counter_Value : String := "") return Dasyure_JSON.Value
   is
      Data : Dasyure_JSON.Value := Create_Object;
      Proj : Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Projection) = Object_Value
         then Projection else Create_Object);
   begin
      Set_Field (Data, "operation", Operation);
      Set_Field (Data, "timeline", "federated");
      Set_Field (Data, "entry_key", Key_At (2, 1));
      Set_Field (Data, "mutation_key", Key_At (1, 1));
      Set_Field (Data, "entry_id", "https://local.example/entries/env");
      Set_Field (Data, "object_id", "https://local.example/objects/env");
      Set_Field (Data, "revision", Revision);
      Set_Field (Data, "projection_kind", "status");
      Set_Field (Data, "projection", Proj);
      if Counter_Kind /= "" then
         declare
            Counter : Dasyure_JSON.Value := Create_Object;
         begin
            Set_Field (Counter, "kind", Counter_Kind);
            Set_Field (Counter, "value", Counter_Value);
            Set_Field (Data, "counter", Counter);
         end;
      end if;
      if Resolution /= "" then
         Set_Field (Data, "resolution", Resolution);
      end if;
      return Data;
   end Delivery_Data;

   function Envelope_Status (Data : Dasyure_JSON.Value) return V2.Envelope_Status is
      Payload : Unbounded_String;
      Status  : V2.Envelope_Status;
   begin
      V2.Encode_Canonical
        (State                 => Q.V2_Ready,
         Queue_ID              => "1788361234567890-02F",
         Logical_ID            => "",
         Scope                 => E.Global_Scope,
         Kind                  => E.Local_Delivery_Job,
         UID                   => "",
         Source                => E.Internal_Source,
         Verified_Key_ID       => "",
         Created_Us            => 1_788_361_234_567_890,
         Due_Us                => 1_788_361_234_567_890,
         Retry_Count           => 0,
         Sanitization_Attempts => 0,
         Last_Result           => S.Result_None,
         Data                  => Data,
         Payload               => Payload,
         Status                => Status);
      return Status;
   end Envelope_Status;

   procedure Route_All
     (Router : in out Dasyure_Sanitizer_Session.Session;
      Config : Dasyure_Server_Config.Server_Config)
   is
      Cycle : Dasyure_Sanitizer_Session.Cycle_Status;
   begin
      for Pass in 1 .. 2000 loop
         Dasyure_Sanitizer_Session.Route_One
           (Router, Config,
            Dasyure_Durable_Spool.V2.Current_Unix_Microseconds, Cycle);
         exit when Cycle = Dasyure_Sanitizer_Session.Sanitizer_Idle;
      end loop;
   end Route_All;

   procedure Validate_All
     (Router : in out Dasyure_Sanitizer_Session.Session;
      Config : Dasyure_Server_Config.Server_Config)
   is
      Cycle  : Dasyure_Sanitizer_Session.Cycle_Status;
      Result : Dasyure_Spool_Validator.Validator_Result;
   begin
      for Pass in 1 .. 2000 loop
         Dasyure_Sanitizer_Session.Validate_One
           (Router, Config,
            Dasyure_Durable_Spool.V2.Current_Unix_Microseconds, Cycle, Result);
         exit when Cycle = Dasyure_Sanitizer_Session.Sanitizer_Idle;
      end loop;
   end Validate_All;

   procedure Drain_Ready (Config : Dasyure_Server_Config.Server_Config) is
   begin
      for Pass in 1 .. 200 loop
         declare
            Users_Work  : constant Natural :=
              Dasyure_Queue.Process_Users (Config, Q.V2_Ready);
            Global_Work : constant Natural :=
              Dasyure_Queue.Process_Global (Config, Q.V2_Ready);
         begin
            exit when Users_Work = 0 and then Global_Work = 0;
         end;
      end loop;
   end Drain_Ready;

   procedure Run_Queue
     (Router : in out Dasyure_Sanitizer_Session.Session;
      Config : Dasyure_Server_Config.Server_Config)
   is
   begin
      for Pass in 1 .. 200 loop
         Route_All (Router, Config);
         Validate_All (Router, Config);
         Drain_Ready (Config);
         declare
            Users_Work  : constant Natural :=
              Dasyure_Queue.Process_Users (Config, Q.V2_Local);
            Global_Work : constant Natural :=
              Dasyure_Queue.Process_Global (Config, Q.V2_Local);
         begin
            exit when Users_Work = 0 and then Global_Work = 0;
         end;
      end loop;
   end Run_Queue;

   Base : constant String := Ada.Command_Line.Argument (1);
   Direct_User : Dasyure_Storage.User;
   Queue_User  : Dasyure_Storage.User;
   Password    : Dasyure_Storage.Text;
   Home        : Delivery_Target;
   Records     : Natural;
   Recovery    : Journal_Recovery_Status;
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");

   Check (Dasyure_Storage.Create_User (Config, "direct", Password),
          "create direct");
   Check (Dasyure_Storage.Open_User (Config, "direct", Direct_User),
          "open direct");
   Home := User_Target (Direct_User, Home_Timeline);
   Recover_Journal (Home, Records, Recovery);
   Check (Recovery = Journal_Recovery_Ready
          or else Recovery = Journal_Recovery_Empty,
          "direct home recovered");

   --  Existing delete: the placeholder object in the job is ignored and
   --  the copy keeps the object of the entry it deletes.
   declare
      Entry_A  : constant String := "https://local.example/entries/a";
      Object_A : constant String := "https://local.example/objects/a";
      Proj_A   : constant Dasyure_JSON.Value := Projection_For (Object_A);
      Gone     : Boolean;
      Object_Digest : Unbounded_String;
      Count    : Natural;
      Live     : Live_Count_Status;
   begin
      Apply_One
        (Home, Upsert_Operation,
         Key_At (4, 1), Key_At (4, 1),
         Entry_A, Object_A, Digest (Proj_A), Proj_A,
         Mutation_Applied, "explicit a");
      Apply_One
        (Home, Delete_Operation,
         Key_At (0, 1), Key_At (0, 1),
         Entry_A, "https://local.example/objects/wrong-placeholder",
         "", Empty_Object, Mutation_Applied,
         "existing delete with wrong placeholder object",
         Resolution => Existing_Resolution);
      Object_Digest := To_Unbounded_String
        (Gone_Object_Digest (Direct_User, "home", Entry_A, Gone));
      Check (Gone and then To_String (Object_Digest) = Names.MD5 (Object_A),
             "gone copy keeps the authoritative object");
      Check (Gone_Count (Direct_User, "home") = 1,
             "one gone copy after the existing delete");
      Live_Count (Home, Count, Live);
      Check (Live = Live_Count_Read and then Count = 0,
             "existing delete takes the entry out");

      Apply_One
        (Home, Delete_Operation,
         Key_At (0, 2), Key_At (0, 2),
         Entry_A, "https://local.example/objects/wrong-placeholder",
         "", Empty_Object, Mutation_Stale,
         "existing delete of an entry already gone",
         Resolution => Existing_Resolution);
      Check (Gone_Count (Direct_User, "home") = 1,
             "a stale existing delete leaves no new copy");

      Apply_One
        (Home, Delete_Operation,
         Key_At (0, 3), Key_At (0, 3),
         "https://local.example/entries/missing",
         "https://local.example/objects/wrong-placeholder",
         "", Empty_Object, Mutation_Stale,
         "existing delete of an absent entry",
         Resolution => Existing_Resolution);
      Check (Gone_Count (Direct_User, "home") = 1,
             "an absent existing delete publishes nothing");
   end;

   --  Existing delete whose candidate is not past the entry's version:
   --  the mutation frontier moves to the exact successor.
   declare
      Entry_B  : constant String := "https://local.example/entries/b";
      Object_B : constant String := "https://local.example/objects/b";
      Proj_B   : constant Dasyure_JSON.Value := Projection_For (Object_B);
      Found    : Boolean;
      Version  : Unbounded_String;
   begin
      Apply_One
        (Home, Upsert_Operation,
         Key_At (3, 2), Key_At (0, 30),
         Entry_B, Object_B, Digest (Proj_B), Proj_B,
         Mutation_Applied, "explicit b with later version");
      Apply_One
        (Home, Delete_Operation,
         Key_At (0, 20), Key_At (0, 20),
         Entry_B, "https://local.example/objects/wrong-placeholder",
         "", Empty_Object, Mutation_Applied,
         "existing delete advances past the current version",
         Resolution => Existing_Resolution);
      Version := To_Unbounded_String
        (Gone_Version (Direct_User, "home", Entry_B, Found));
      Check (Found
             and then Dasyure_Local_Delivery_Helpers.Order_Key_Is_Later
               (To_String (Version), Key_At (0, 30)),
             "the delete's stored version is later than the entry's");
   end;

   --  Explicit resolution still refuses another object.
   declare
      Entry_C  : constant String := "https://local.example/entries/c";
      Object_C : constant String := "https://local.example/objects/c";
      Proj_C   : constant Dasyure_JSON.Value := Projection_For (Object_C);
      Count    : Natural;
      Live     : Live_Count_Status;
   begin
      Apply_One
        (Home, Upsert_Operation,
         Key_At (3, 3), Key_At (3, 3),
         Entry_C, Object_C, Digest (Proj_C), Proj_C,
         Mutation_Applied, "explicit c");
      Apply_One
        (Home, Delete_Operation,
         Key_At (0, 5), Key_At (0, 5),
         Entry_C, "https://local.example/objects/other",
         "", Empty_Object, Mutation_Conflict,
         "explicit delete with another object conflicts");
      Live_Count (Home, Count, Live);
      Check (Live = Live_Count_Read and then Count = 1,
             "the conflicting explicit delete leaves c live");
   end;

   --  Object resolution: a counter finds the live entry by object identity
   --  and takes the entry identity from the stored copy.
   declare
      Entry_D   : constant String := "https://local.example/entries/d";
      Object_D  : constant String := "https://local.example/objects/d";
      Proj_D    : constant Dasyure_JSON.Value := Projection_For (Object_D);
      Starer    : constant String := "https://remote.example/users/starer";
      Found     : Dasyure_JSON.Value;
      Complete  : Boolean;
      Items     : Dasyure_JSON.Value;
      Next      : Timeline_Cursor;
      More      : Boolean;
      Tag       : Unbounded_String;
      Gen       : Natural;
      Window    : Window_Status;
      Count     : Natural;
      Live      : Live_Count_Status;
   begin
      Apply_One
        (Home, Upsert_Operation,
         Key_At (3, 4), Key_At (3, 4),
         Entry_D, Object_D, Digest (Proj_D), Proj_D,
         Mutation_Applied, "explicit d");
      Apply_One
        (Home, Upsert_Operation,
         Key_At (1, 1), Key_At (1, 1),
         "https://local.example/entries/placeholder-d", Object_D,
         "", Empty_Object, Mutation_Applied,
         "object counter on live d",
         Counter => Dasyure_Local_Delivery_Helpers.Add_Star,
         Counter_Value => Starer,
         Resolution => Object_Resolution);
      Copies_Where (Home, Holds_Any'Access, Found, Complete);
      Check (Complete and then Length (Found) = 2,
             "both c and d are live copies");
      declare
         D_Found : Boolean := False;
      begin
         for I in 1 .. Length (Found) loop
            if String_Field (Get (Found, I), "object_id") = Object_D then
               D_Found := True;
               Check
                 (String_Field (Get (Found, I), "entry_id") = Entry_D,
                  "counter stored the authoritative entry id");
               Check
                 (String_Field (Get (Found, I), "object_id") = Object_D,
                  "counter stored the authoritative object id");
            end if;
         end loop;
         Check (D_Found, "the counter copy of d is found by its object");
      end;
      Read_Window
        (Home, First_Cursor (Home), 20, Items, Next, More, Tag, Gen, Window);
      Check (Window = Window_Read and then Length (Items) >= 1,
             "window read after object counter");
      if Window = Window_Read and then Length (Items) >= 1 then
         declare
            First : constant Dasyure_JSON.Value := Get (Items, 1);
            Stars : constant Dasyure_JSON.Value :=
              Field (First, "instance_starred_by");
         begin
            Check (String_Field (First, "id") = Object_D,
                   "newest window item is d");
            Check (Natural_Field (First, "favourites_count") = 1,
                   "the object counter updated favourites_count");
            Check (Length (Stars) = 1
                   and then Dasyure_JSON.As_String (Element (Stars, 1)) = Starer,
                   "the starer is in instance_starred_by");
         end;
      end if;

      Apply_One
        (Home, Upsert_Operation,
         Key_At (1, 2), Key_At (1,2),
         "https://local.example/entries/placeholder-missing",
         "https://local.example/objects/missing-d",
         "", Empty_Object, Mutation_Stale,
         "object counter for an absent object",
         Counter => Dasyure_Local_Delivery_Helpers.Add_Star,
         Counter_Value => Starer,
         Resolution => Object_Resolution);
      Live_Count (Home, Count, Live);
      Check (Live = Live_Count_Read and then Count = 2,
             "the absent counter adds no entry");

      Apply_One
        (Home, Delete_Operation,
         Key_At (0, 10), Key_At (0, 10),
         Entry_D, "https://local.example/objects/wrong-placeholder",
         "", Empty_Object, Mutation_Applied,
         "existing delete of d",
         Resolution => Existing_Resolution);
      Apply_One
        (Home, Upsert_Operation,
         Key_At (0, 11), Key_At (0,11),
         "https://local.example/entries/placeholder-d", Object_D,
         "", Empty_Object, Mutation_Stale,
         "object counter for a deleted entry",
         Counter => Dasyure_Local_Delivery_Helpers.Add_Star,
         Counter_Value => Starer,
         Resolution => Object_Resolution);
      Live_Count (Home, Count, Live);
      Check (Live = Live_Count_Read and then Count = 1,
             "the counter does not resurrect a deleted entry");
   end;

   --  Read-only membership used outside the local worker consults the
   --  listing, not the index: live and gone copies both exist.
   declare
      Entry_E : constant String := "https://local.example/entries/e";
      Proj_E  : constant Dasyure_JSON.Value := Projection_For (Entry_E);
   begin
      Apply_One
        (Home, Upsert_Operation,
         Key_At (3, 5), Key_At (3, 5),
         Entry_E, Entry_E, Digest (Proj_E), Proj_E,
         Mutation_Applied, "explicit e");
      Check (Entry_Exists_Without_Index (Home, Entry_E),
             "live entry is found without the index");
      Apply_One
        (Home, Delete_Operation,
         Key_At (0, 20), Key_At (0, 20),
         Entry_E, Entry_E, "", Empty_Object, Mutation_Applied,
         "existing delete of e",
         Resolution => Existing_Resolution);
      Check (Entry_Exists_Without_Index (Home, Entry_E),
             "gone entry is found without the index");
      Check (not Entry_Exists_Without_Index
               (Home, "https://local.example/entries/never"),
             "absent identity is not found");
   end;

   --  Envelope validation of every resolution shape.
   declare
      Proj : constant Dasyure_JSON.Value :=
        Projection_For ("https://local.example/objects/env");
   begin
      Check
        (Envelope_Status
           (Delivery_Data ("upsert", "", Digest (Proj), Proj)) = V2.Envelope_OK,
         "explicit upsert envelope accepted");
      Check
        (Envelope_Status
           (Delivery_Data
              ("delete", "existing", "", Dasyure_JSON.Create_Null))
           = V2.Envelope_OK,
         "existing delete envelope accepted");
      Check
        (Envelope_Status
           (Delivery_Data
              ("upsert", "existing", Digest (Proj), Proj))
           = V2.Invalid_Job_Data,
         "existing upsert rejected");
      Check
        (Envelope_Status
           (Delivery_Data
              ("delete", "bogus", "", Dasyure_JSON.Create_Null))
           = V2.Invalid_Job_Data,
         "unknown resolution rejected");
      Check
        (Envelope_Status
           (Delivery_Data
              ("upsert", "object", "", Dasyure_JSON.Create_Null,
               "add-star", "https://remote.example/users/a"))
           = V2.Envelope_OK,
         "object counter envelope accepted");
      Check
        (Envelope_Status
           (Delivery_Data
              ("upsert", "object", Digest (Proj), Proj))
           = V2.Invalid_Job_Data,
         "object resolution without a counter rejected");
      Check
        (Envelope_Status
           (Delivery_Data
              ("delete", "object", "", Dasyure_JSON.Create_Null,
               "add-star", "https://remote.example/users/a"))
           = V2.Invalid_Job_Data,
         "object resolution on a delete rejected");
      Check
        (Envelope_Status
           (Delivery_Data
              ("delete", "existing", "", Dasyure_JSON.Create_Null,
               "add-star", "https://remote.example/users/a"))
           = V2.Invalid_Job_Data,
         "existing resolution with a counter rejected");
   end;

   --  The whole queue path: publish an explicit entry, a counter that
   --  resolves by object, and a maintenance delete that resolves by entry
   --  identity, and let routing, validation and the local worker run them.
   declare
      Entry_Q  : constant String := "https://local.example/entries/queue";
      Object_Q : constant String := "https://local.example/objects/queue";
      Proj_Q   : constant Dasyure_JSON.Value := Projection_For (Object_Q);
      Starer   : constant String := "https://remote.example/users/queue-starer";
      Router   : Dasyure_Sanitizer_Session.Session;
      Target   : Delivery_Target;
      Count    : Natural;
      Live     : Live_Count_Status;
      Items    : Dasyure_JSON.Value;
      Next     : Timeline_Cursor;
      More     : Boolean;
      Tag      : Unbounded_String;
      Gen      : Natural;
      Window   : Window_Status;
   begin
      Check (Dasyure_Storage.Create_User (Config, "queueuser", Password),
             "create queueuser");
      Check (Dasyure_Storage.Open_User (Config, "queueuser", Queue_User),
             "open queueuser");
      Target := User_Target (Queue_User, Groups_Timeline);
      Dasyure_Sanitizer_Session.Open
        (Router, Base, Dasyure_Spool_V2_Runtime.Generation);

      Check
        (Dasyure_Queue_Publisher.Publish_Local_Delivery
           (Base            => Base,
            UID             => "queueuser",
            Parent_Job_ID   => "resolution-upsert",
            Timeline        => Groups_Timeline,
            Operation       => Upsert_Operation,
            Entry_Key       => Key_At (4, 10),
            Mutation_Key    => Key_At (4, 10),
            Entry_ID        => Entry_Q,
            Object_ID       => Object_Q,
            Revision        => Digest (Proj_Q),
            Projection_Type => Status_Projection,
            Projection      => Proj_Q),
         "publish queue upsert");
      Run_Queue (Router, Config);
      Live_Count (Target, Count, Live);
      Check (Live = Live_Count_Read and then Count = 1,
             "queue upsert is live");

      Check
        (Dasyure_Queue_Publisher.Publish_Local_Delivery
           (Base            => Base,
            UID             => "queueuser",
            Parent_Job_ID   => "resolution-star",
            Timeline        => Groups_Timeline,
            Operation       => Upsert_Operation,
            Entry_Key       => Key_At (1, 10),
            Mutation_Key    => Key_At (1, 10),
            Entry_ID        => "https://local.example/entries/placeholder-q",
            Object_ID       => Object_Q,
            Revision        => "",
            Projection_Type => Status_Projection,
            Projection      => Empty_Object,
            Counter_Kind    => Dasyure_Local_Delivery_Helpers.Add_Star,
            Counter_Value   => Starer,
            Resolution      => Object_Resolution),
         "publish queue object counter");
      Run_Queue (Router, Config);
      Live_Count (Target, Count, Live);
      Check (Live = Live_Count_Read and then Count = 1,
             "queue object counter leaves one live copy");
      Read_Window
        (Target, First_Cursor (Target), 20, Items, Next, More, Tag, Gen, Window);
      Check (Window = Window_Read and then Length (Items) = 1
             and then String_Field (Get (Items, 1), "id") = Object_Q
             and then Natural_Field (Get (Items, 1), "favourites_count") = 1,
             "queue object counter updated the projection");

      Check
        (Dasyure_Queue_Publisher.Publish_Local_Delivery
           (Base            => Base,
            UID             => "queueuser",
            Parent_Job_ID   => "resolution-delete",
            Timeline        => Groups_Timeline,
            Operation       => Delete_Operation,
            Entry_Key       => Key_At (0, 10),
            Mutation_Key    => Key_At (0, 10),
            Entry_ID        => Entry_Q,
            Object_ID       => "https://local.example/objects/wrong-q",
            Revision        => "",
            Projection_Type => Status_Projection,
            Projection      => Empty_Object,
            Resolution      => Existing_Resolution),
         "publish queue existing delete");
      Run_Queue (Router, Config);
      Live_Count (Target, Count, Live);
      Check (Live = Live_Count_Read and then Count = 0,
             "queue existing delete takes the entry out");
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("resolution selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Resolution_Selftest;
