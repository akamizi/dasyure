with Ada.Command_Line;
with Ada.Calendar;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_FS;
with Stabbypossum_Local_Delivery; use Stabbypossum_Local_Delivery;
with Stabbypossum_Local_Delivery_Purge;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Local_Delivery_Phase_Three_Selftest is
   use type Ada.Calendar.Time;
   use type Ada.Directories.File_Kind;
   use type Stabbypossum_FS.Bounded_Read_Status;
   use type Stabbypossum_FS.Mutation_Status;
   use type Entry_Key_Reservation_Status;
   use type Stabbypossum_Local_Delivery_Purge.Delete_Preparation_Status;
   use type Stabbypossum_Local_Delivery_Purge.Membership_Age_Status;
   use type Stabbypossum_Local_Delivery_Purge.Reference_Status;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Order_Key
     (Value    : Natural;
      Sequence : String := "000") return String
   is
      Result    : String (1 .. 20) := (others => '0');
      Remaining : Natural := Value;
   begin
      if Sequence'Length /= 3 then
         return "invalid";
      end if;
      Result (17) := '-';
      Result (18 .. 20) := Sequence;
      for Position in reverse 1 .. 16 loop
         Result (Position) :=
           Character'Val (Character'Pos ('0') + Remaining mod 10);
         Remaining := Remaining / 10;
      end loop;
      return Result;
   end Order_Key;

   function Projection_For (Label : String) return Stabbypossum_JSON.Value is
      Projection : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Projection, "id", "https://remote.example/objects/" & Label);
      Stabbypossum_JSON.Set_Field (Projection, "content", "projection-" & Label);
      return Projection;
   end Projection_For;

   function Sized_Projection
     (Label        : String;
      Filler_Bytes : Natural) return Stabbypossum_JSON.Value
   is
      Projection : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Projection, "id", "https://remote.example/objects/" & Label);
      Stabbypossum_JSON.Set_Field (Projection, "content", "projection-" & Label & String'(1 .. Filler_Bytes =>
        'x'));
      return Projection;
   end Sized_Projection;

   function Capacity_Projection
     (Label        : String;
      Filler_Bytes : Positive) return Stabbypossum_JSON.Value
   is
      Projection : Stabbypossum_JSON.Value := Create_Object;
      First_Part : constant Natural := Filler_Bytes / 2;
      Last_Part  : constant Natural := Filler_Bytes - First_Part;
   begin
      Stabbypossum_JSON.Set_Field (Projection, "id", "https://remote.example/objects/" & Label);
      Stabbypossum_JSON.Set_Field (Projection, "content",
         "projection-" & Label & String'(1 .. First_Part => 'x'));
      Stabbypossum_JSON.Set_Field (Projection, "summary", String'(1 .. Last_Part => 'x'));
      return Projection;
   end Capacity_Projection;

   function Deep_Projection return Stabbypossum_JSON.Value is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      for Level in 1 .. 65 loop
         declare
            Outer : Stabbypossum_JSON.Value := Create_Object;
         begin
            Stabbypossum_JSON.Set_Field (Outer, "nested", Result);
            Result := Outer;
         end;
      end loop;
      return Result;
   end Deep_Projection;

   function Padded_Identity
     (Prefix : String;
      Number : Positive) return String
   is
      Head : constant String := Prefix & Positive'Image (Number) & "-";
   begin
      return Head & String'(1 .. 8_192 - Head'Length => 'x');
   end Padded_Identity;

   function Projection_Digest (Projection : Stabbypossum_JSON.Value) return String is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest (Write (Projection));
   begin
      return String (Digest);
   end Projection_Digest;

   function Strict_String_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return String
     renames Stabbypossum_JSON.Require_String_Field;

   function Strict_Natural_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return Natural
     renames Stabbypossum_JSON.Require_Natural_Field;

   function Strict_Boolean_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return Boolean
     renames Stabbypossum_JSON.Get;

   function Mutation_Data
     (Timeline         : String;
      Operation        : String;
      Entry_Key        : String;
      Mutation_Key     : String;
      Entry_ID         : String;
      Object_ID        : String;
      Revision         : String;
      Projection_Kind  : String;
      Projection       : Stabbypossum_JSON.Value;
      Include_Revision : Boolean := True;
      Include_Schema   : Boolean := False) return Stabbypossum_JSON.Value
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Data, "operation", Operation);
      Stabbypossum_JSON.Set_Field (Data, "timeline", Timeline);
      Stabbypossum_JSON.Set_Field (Data, "entry_key", Entry_Key);
      Stabbypossum_JSON.Set_Field (Data, "mutation_key", Mutation_Key);
      Stabbypossum_JSON.Set_Field (Data, "entry_id", Entry_ID);
      Stabbypossum_JSON.Set_Field (Data, "object_id", Object_ID);
      if Include_Revision then
         Stabbypossum_JSON.Set_Field (Data, "revision", Revision);
      end if;
      Stabbypossum_JSON.Set_Field (Data, "projection_kind", Projection_Kind);
      Stabbypossum_JSON.Set_Field (Data, "projection", Projection);
      if Include_Schema then
         Stabbypossum_JSON.Set_Field (Data, "schema", 1);
      end if;
      return Data;
   end Mutation_Data;

   procedure Make_Upsert
     (Target       : Delivery_Target;
      Entry_Number : Natural;
      Mutation_No  : Natural;
      Identity     : String;
      Label        : String;
      Result       : out Timeline_Mutation;
      Status       : out Decode_Status)
   is
      Projection : constant Stabbypossum_JSON.Value := Projection_For (Label);
   begin
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Order_Key (Entry_Number),
         Mutation_Key    => Order_Key (Mutation_No),
         Entry_ID        => "https://remote.example/entries/" & Identity,
         Object_ID       => "https://remote.example/objects/" & Identity,
         Revision        => Projection_Digest (Projection),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Result,
         Status          => Status);
   end Make_Upsert;

   procedure Apply_Upsert
     (Target       : Delivery_Target;
      Entry_Number : Natural;
      Mutation_No  : Natural;
      Identity     : String;
      Label        : String;
      Expected     : Apply_Status;
      Context      : String)
   is
      Mutation : Timeline_Mutation;
      Decode   : Decode_Status;
      Applied  : Apply_Status;
   begin
      Make_Upsert
        (Target, Entry_Number, Mutation_No, Identity, Label, Mutation, Decode);
      Check (Decode = Decode_OK, Context & " decode");
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check (Applied = Expected, Context & " apply");
      end if;
   end Apply_Upsert;

   procedure Check_Decode_Rejections
     (Home_Target         : Delivery_Target;
      Notification_Target : Delivery_Target;
      Invalid_Target      : Delivery_Target)
   is
      Projection : constant Stabbypossum_JSON.Value := Projection_For ("decode");
      Empty       : constant Stabbypossum_JSON.Value := Create_Object;
      Revision   : constant String := Projection_Digest (Projection);
      Data       : Stabbypossum_JSON.Value;
      Mutation   : Timeline_Mutation;
      Status     : Decode_Status;
      Applied    : Apply_Status;
      Page       : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;
      Pages      : Natural;
      Entries    : Natural;
      Validation : Validation_Status;
   begin
      Create_Mutation
        (Invalid_Target, Upsert_Operation, Order_Key (1), Order_Key (1),
         "entry", "object", Revision, Status_Projection, Projection,
         Mutation, Status);
      Check (Status = Stabbypossum_Local_Delivery.Invalid_Target,
             "create rejects invalid target");

      Apply (Invalid_Target, Mutation, Applied);
      Check (Applied = Apply_Invalid_Target, "apply rejects invalid target");

      Create_Mutation
        (Home_Target, Upsert_Operation, Order_Key (1), Order_Key (1),
         "entry", "object", Revision, Notification_Projection, Projection,
         Mutation, Status);
      Check (Status = Invalid_Mutation_Shape,
             "home rejects notification projection");

      Create_Mutation
        (Home_Target, Upsert_Operation, Order_Key (1), Order_Key (1),
         "entry", "object", String'(1 .. 64 => '0'), Status_Projection,
         Projection,
         Mutation, Status);
      Check (Status = Invalid_Projection_Digest,
             "create rejects wrong projection digest");

      Create_Mutation
        (Home_Target, Delete_Operation, Order_Key (1), Order_Key (2),
         "entry", "object", "", Status_Projection, Projection,
         Mutation, Status);
      Check (Status = Invalid_Mutation_Shape,
             "delete rejects nonempty projection");

      Data := Mutation_Data
        ("home", "upsert", Order_Key (1), Order_Key (1), "entry", "object",
         Revision, "status", Projection, Include_Revision => False);
      Decode_Mutation (Home_Target, Data, Mutation, Status);
      Check (Status = Invalid_Field_Set, "decode rejects missing field");

      Data := Mutation_Data
        ("home", "upsert", Order_Key (1), Order_Key (1), "entry", "object",
         Revision, "status", Projection, Include_Schema => True);
      Decode_Mutation (Home_Target, Data, Mutation, Status);
      Check (Status = Invalid_Field_Set, "decode rejects schema field in data");

      Data := Mutation_Data
        ("home", "upsert", Order_Key (1), Order_Key (1), "entry", "object",
         Revision, "status", Projection);
      Stabbypossum_JSON.Set_Field (Data, "entry_key", 7);
      Decode_Mutation (Home_Target, Data, Mutation, Status);
      Check (Status = Invalid_Field_Type, "decode rejects wrong field type");

      Data := Mutation_Data
        ("groups", "upsert", Order_Key (1), Order_Key (1), "entry", "object",
         Revision, "status", Projection);
      Decode_Mutation (Home_Target, Data, Mutation, Status);
      Check (Status = Invalid_Target_Binding,
             "decode rejects timeline binding mismatch");

      Data := Mutation_Data
        ("home", "replace", Order_Key (1), Order_Key (1), "entry", "object",
         Revision, "status", Projection);
      Decode_Mutation (Home_Target, Data, Mutation, Status);
      Check (Status = Invalid_Mutation_Shape,
             "decode rejects unknown operation");

      Data := Mutation_Data
        ("notifications", "upsert", Order_Key (1), Order_Key (1),
         "notification-entry", "notification-object", Revision, "status",
         Projection);
      Decode_Mutation (Notification_Target, Data, Mutation, Status);
      Check (Status = Invalid_Mutation_Shape,
             "notifications reject status projection");

      Data := Mutation_Data
        ("home", "delete", Order_Key (1), Order_Key (2), "entry", "object",
         "", "status", Empty);
      Decode_Mutation (Home_Target, Data, Mutation, Status);
      Check (Status = Decode_OK, "decode accepts canonical delete");

      Data := Mutation_Data
        ("notifications", "upsert", Order_Key (10), Order_Key (10),
         "notification-entry", "notification-object", Revision,
         "notification", Projection);
      Decode_Mutation (Notification_Target, Data, Mutation, Status);
      Check (Status = Decode_OK, "decode accepts canonical notification");
      if Status = Decode_OK then
         Apply (Notification_Target, Mutation, Applied);
         Check (Applied = Mutation_Applied,
                "decoded notification mutation applied");
      end if;

      Read_Head (Notification_Target, Page, Read_Result);
      Check (Read_Result = Page_Read, "read notifications head");
      if Read_Result = Page_Read then
         Check (Strict_String_Field (Page, "timeline") = "notifications",
                "notifications page target binding");
      end if;
      Validate_Timeline
        (Notification_Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Valid and then Pages = 1 and then Entries = 1,
         "notifications timeline validates");
   end Check_Decode_Rejections;

   procedure Check_Projection_Boundaries (Home_Target : Delivery_Target) is
      Wide       : constant Stabbypossum_JSON.Value :=
        Sized_Projection ("wide", 65_537);
      Mutation   : Timeline_Mutation;
      Status     : Decode_Status;
   begin
      -- The bounded JSON helper now rejects excessive nesting while the
      -- value is constructed, before it can reach local delivery. Retain
      -- the storage boundary assertion if construction ever succeeds.
      declare
         Deep : Stabbypossum_JSON.Value;
      begin
         Deep := Deep_Projection;
         Create_Mutation
           (Home_Target, Upsert_Operation, Order_Key (700), Order_Key (700),
            "deep-entry", "deep-object", Projection_Digest (Deep),
            Status_Projection, Deep, Mutation, Status);
         Check
           (Status = Invalid_Mutation_Shape,
            "projection over lexical depth limit rejected before storage");
      exception
         when Stabbypossum_JSON.Resource_Limit =>
            Check (True, "projection depth rejected by bounded JSON helper");
      end;

      Create_Mutation
        (Home_Target, Upsert_Operation, Order_Key (701), Order_Key (701),
         "wide-entry", "wide-object", Projection_Digest (Wide),
         Status_Projection, Wide, Mutation, Status);
      Check
        (Status = Invalid_Mutation_Shape,
         "projection over lexical string limit rejected before storage");
   end Check_Projection_Boundaries;

   procedure Check_Read_Failure_Distinction
     (Target : Delivery_Target;
      Root   : String)
   is
      Timeline_Root : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Root, "timeline-v1"), "home");
      Head_Path : constant String :=
        Ada.Directories.Compose (Timeline_Root, "head.json");
      Page       : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
   begin
      --  A directory at the file path is a stable non-missing read failure.
      --  It must never be interpreted as an empty timeline and overwritten.
      Ada.Directories.Create_Path (Head_Path);
      Read_Head (Target, Page, Read_Result);
      Check
        (Read_Result = Read_IO_Error,
         "timeline read distinguishes IO failure from missing head");

      Make_Upsert
        (Target, 1, 1, "io-failure", "io-failure",
         Mutation, Decode);
      Check (Decode = Decode_OK, "IO failure fixture mutation decodes");
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check
           (Applied = Timeline_IO_Error,
            "IO-failed head is not treated as empty during apply");
      end if;
      Check
        (Ada.Directories.Exists (Head_Path)
         and then Ada.Directories.Kind (Head_Path) = Ada.Directories.Directory,
         "IO-failed head path is not overwritten");
   end Check_Read_Failure_Distinction;

   procedure Check_Archive_No_Replace
     (Target : Delivery_Target;
      Root   : String)
   is
      Pages_Root : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (Root, "timeline-v1"), "groups"),
           "pages");
      Head        : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;
      Page_ID     : Unbounded_String;
      Archive_Path : Unbounded_String;
      Write_Result : Stabbypossum_FS.Mutation_Status;
      Raw         : Unbounded_String;
      Raw_Result  : Stabbypossum_FS.Bounded_Read_Status;
      Mutation    : Timeline_Mutation;
      Decode      : Decode_Status;
      Applied     : Apply_Status;
   begin
      for Number in 1 .. 20 loop
         Apply_Upsert
           (Target, Number, Number,
            "no-replace-" & Order_Key (Number),
            "no-replace-" & Order_Key (Number),
            Mutation_Applied,
            "no-replace item" & Natural'Image (Number));
      end loop;

      Read_Head (Target, Head, Read_Result);
      Check (Read_Result = Page_Read, "no-replace fixture head readable");
      if Read_Result /= Page_Read then
         return;
      end if;
      Page_ID := To_Unbounded_String (Strict_String_Field (Head, "page_id"));
      Archive_Path :=
        To_Unbounded_String
          (Ada.Directories.Compose
             (Pages_Root, "page-" & To_String (Page_ID) & ".json"));
      Stabbypossum_FS.Write_Durable_New_Storage_File_Under
        (Root   => Root,
         Path   => To_String (Archive_Path),
         Value  => "conflicting-existing-archive",
         Status => Write_Result);
      Check
        (Write_Result = Stabbypossum_FS.Mutation_Succeeded,
         "no-replace fixture archive published");

      Make_Upsert
        (Target, 21, 21, "no-replace-21", "no-replace-21",
         Mutation, Decode);
      Check (Decode = Decode_OK, "no-replace rotation mutation decodes");
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check
           (Applied = Timeline_IO_Error,
            "conflicting archive prevents rotation");
      end if;

      Stabbypossum_FS.Read_Exact_File_Under
        (Root    => Root,
         Path    => To_String (Archive_Path),
         Maximum => 128,
         Value   => Raw,
         Status  => Raw_Result);
      Check
        (Raw_Result = Stabbypossum_FS.Read_Succeeded
         and then To_String (Raw) = "conflicting-existing-archive",
         "archive publication never replaces an existing target");
      Read_Head (Target, Head, Read_Result);
      Check
        (Read_Result = Page_Read
         and then Strict_Natural_Field (Head, "count") = 20
         and then Strict_String_Field (Head, "next_page") = "",
         "failed archive publication leaves head unchanged");
   end Check_Archive_No_Replace;

   procedure Check_Incomplete_Chain_No_Append
     (Target : Delivery_Target;
      Root   : String)
   is
      Head_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (Root, "timeline-v1"), "home"),
           "head.json");
      Head        : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;
      Original    : Unbounded_String;
      Mutation    : Timeline_Mutation;
      Decode      : Decode_Status;
      Applied     : Apply_Status;
      Pages       : Natural;
      Entries     : Natural;
      Validation  : Validation_Status;
   begin
      Apply_Upsert
        (Target, 10, 10, "incomplete-existing", "incomplete-existing",
         Mutation_Applied, "incomplete chain fixture");
      Read_Head (Target, Head, Read_Result);
      Check (Read_Result = Page_Read, "incomplete chain fixture readable");
      if Read_Result /= Page_Read then
         return;
      end if;

      Stabbypossum_JSON.Set_Field (Head, "next_page", Order_Key (0));
      Original := To_Unbounded_String (Write (Head));
      Check
        (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
           (Root      => Root,
            Path      => Head_Path,
            Value     => To_String (Original),
            Overwrite => True),
         "incomplete chain fixture stored");

      Make_Upsert
        (Target, 20, 20, "incomplete-new", "incomplete-new",
         Mutation, Decode);
      Check (Decode = Decode_OK, "incomplete chain mutation decodes");
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check
           (Applied = Timeline_Corrupt,
            "incomplete traversal rejects without appending");
      end if;
      Read_Head (Target, Head, Read_Result);
      Check
        (Read_Result = Page_Read
         and then Write (Head) = To_String (Original),
         "incomplete traversal performs no write");
      Validate_Timeline (Target, Pages, Entries, Validation);
      Check
        (Validation = Validation_Corrupt,
         "incomplete chain remains explicitly corrupt");
   end Check_Incomplete_Chain_No_Append;

   procedure Check_Mutation_Semantics
     (Home_Target      : Delivery_Target;
      Federated_Target : Delivery_Target;
      Authored_Target  : Delivery_Target)
   is
      Mutation      : Timeline_Mutation;
      Other         : Timeline_Mutation;
      Decode        : Decode_Status;
      Applied       : Apply_Status;
      Page          : Stabbypossum_JSON.Value;
      Read_Result   : Read_Status;
      Items         : Stabbypossum_JSON.Value;
      Item          : Stabbypossum_JSON.Value;
      Projection    : constant Stabbypossum_JSON.Value := Projection_For ("federated");
      Empty         : constant Stabbypossum_JSON.Value := Create_Object;
      Pages         : Natural;
      Entries       : Natural;
      Validation    : Validation_Status;
   begin
      Create_Mutation
        (Federated_Target, Upsert_Operation, Order_Key (50), Order_Key (50),
         "https://remote.example/entries/federated",
         "https://remote.example/objects/federated",
         Projection_Digest (Projection), Status_Projection, Projection,
         Mutation, Decode);
      Check (Decode = Decode_OK, "federated target accepts status mutation");
      if Decode = Decode_OK then
         Apply (Federated_Target, Mutation, Applied);
         Check (Applied = Mutation_Applied, "federated upsert applied");
         Apply (Home_Target, Mutation, Applied);
         Check (Applied = Apply_Invalid_Mutation,
                "mutation cannot cross target binding");
      end if;

      Validate_Timeline (Federated_Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Valid and then Pages = 1 and then Entries = 1,
         "federated timeline validates");

      Make_Upsert
        (Home_Target, 100, 100, "stable", "initial", Mutation, Decode);
      Check (Decode = Decode_OK, "initial upsert decode");
      if Decode = Decode_OK then
         Apply (Home_Target, Mutation, Applied);
         Check (Applied = Mutation_Applied, "initial upsert applied");
         Apply (Home_Target, Mutation, Applied);
         Check (Applied = Mutation_Replayed, "identical upsert replayed");
      end if;

      Make_Upsert
        (Home_Target, 100, 99, "stable", "stale", Other, Decode);
      Check (Decode = Decode_OK, "stale upsert decode");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check (Applied = Mutation_Stale, "older mutation acknowledged stale");
      end if;

      Make_Upsert
        (Home_Target, 100, 100, "stable", "conflict", Other, Decode);
      Check (Decode = Decode_OK, "conflicting upsert decode");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check (Applied = Mutation_Conflict,
                "equal mutation key with new digest conflicts");
      end if;

      Make_Upsert
        (Home_Target, 100, 101, "stable", "updated", Other, Decode);
      Check (Decode = Decode_OK, "newer upsert decode");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check (Applied = Mutation_Applied, "newer upsert replaces projection");
      end if;

      Make_Upsert
        (Home_Target, 100, 102, "collision", "collision", Other, Decode);
      Check (Decode = Decode_OK, "entry-key collision decode");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check (Applied = Mutation_Conflict,
                "entry key cannot identify two entries");
      end if;

      Create_Mutation
        (Home_Target, Delete_Operation, Order_Key (100), Order_Key (102),
         "https://remote.example/entries/stable",
         "https://remote.example/objects/stable", "", Status_Projection,
         Empty, Other, Decode);
      Check (Decode = Decode_OK, "delete decode");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check (Applied = Mutation_Applied, "delete creates tombstone");
         Apply (Home_Target, Other, Applied);
         Check (Applied = Mutation_Replayed, "delete replay is idempotent");
      end if;

      Apply (Home_Target, Mutation, Applied);
      Check (Applied = Mutation_Stale,
             "old upsert cannot resurrect a tombstone");

      Read_Head (Home_Target, Page, Read_Result);
      Check (Read_Result = Page_Read, "read home head");
      if Read_Result = Page_Read then
         Check (Strict_Natural_Field (Page, "count") = 1, "home head item count");
         Items := Stabbypossum_JSON.Get (Page, "items");
         Item := Get (Items, 1);
         Check (Strict_Boolean_Field (Item, "deleted"), "stored item is tombstone");
         Check (Strict_String_Field (Item, "revision") = "",
                "tombstone revision empty");
         Check
           (String'(Write (Stabbypossum_JSON.Get (Item, "projection"))) = "{}",
                "tombstone projection empty");
      end if;

      Validate_Timeline (Home_Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Valid and then Pages = 1 and then Entries = 1,
         "home tombstone timeline validates");

      --  A negative mutation is durable even if its upsert child has not yet
      --  reached local delivery.  The delayed child chose an older, different
      --  insertion key; it must be acknowledged stale rather than resurrected
      --  or mistaken for a new identity.
      Create_Mutation
        (Home_Target, Delete_Operation, Order_Key (300), Order_Key (300),
         "https://remote.example/entries/delete-first",
         "https://remote.example/objects/delete-first", "",
         Status_Projection, Empty, Other, Decode);
      Check (Decode = Decode_OK, "delete-before-upsert decode");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check
           (Applied = Mutation_Applied,
            "delete-before-upsert materializes negative mutation");
      end if;

      Make_Upsert
        (Home_Target, 299, 299, "delete-first", "delayed-before-delete",
         Other, Decode);
      Check (Decode = Decode_OK, "delayed older upsert decodes");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check
           (Applied = Mutation_Stale,
            "delayed older upsert with different entry key is stale");
      end if;

      declare
         Records : Natural := 0;
         Recovery : Journal_Recovery_Status;
      begin
         Recover_Journal (Home_Target, Records, Recovery);
         Check
           (Recovery = Journal_Recovery_Ready,
            "negative identity journal recovers");
         if Decode = Decode_OK then
            Apply (Home_Target, Other, Applied);
            Check
              (Applied = Mutation_Stale,
               "recovered negative identity still rejects delayed upsert");
         end if;
      end;

      Make_Upsert
        (Home_Target, 301, 301, "delete-first", "newer-different-key",
         Other, Decode);
      Check (Decode = Decode_OK, "newer different-key upsert decodes");
      if Decode = Decode_OK then
         Apply (Home_Target, Other, Applied);
         Check
           (Applied = Mutation_Conflict,
            "newer mutation cannot rebind deleted identity");
      end if;

      Validate_Timeline (Home_Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Valid and then Entries = 2,
         "delete-first tombstone remains the only second identity");

      --  Authored uses the same negative-first rule.  This is specifically
      --  the local Delete-before-Create/Update race: the Delete producer must
      --  be able to reserve the identity even when no authored page item has
      --  been materialized yet.
      Create_Mutation
        (Authored_Target, Delete_Operation, Order_Key (400), Order_Key (400),
         "https://remote.example/entries/authored-delete-first",
         "https://remote.example/objects/authored-delete-first", "",
         Status_Projection, Empty, Other, Decode);
      Check (Decode = Decode_OK, "authored delete-before-upsert decode");
      if Decode = Decode_OK then
         Apply (Authored_Target, Other, Applied);
         Check
           (Applied = Mutation_Applied,
            "authored delete-before-upsert materializes negative mutation");
      end if;

      Make_Upsert
        (Authored_Target, 399, 399, "authored-delete-first",
         "authored-delayed-before-delete", Other, Decode);
      Check (Decode = Decode_OK, "authored delayed older upsert decodes");
      if Decode = Decode_OK then
         Apply (Authored_Target, Other, Applied);
         Check
           (Applied = Mutation_Stale,
            "authored delayed older upsert cannot resurrect status");
      end if;

      Validate_Timeline (Authored_Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Valid and then Entries = 1,
         "authored delete-first tombstone remains authoritative");
   end Check_Mutation_Semantics;

   procedure Check_Rotation (Groups_Target : Delivery_Target) is
      Page        : Stabbypossum_JSON.Value;
      Archive     : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;
      Next_ID     : Unbounded_String;
      Pages       : Natural;
      Entries     : Natural;
      Validation  : Validation_Status;
   begin
      Validate_Timeline (Groups_Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Empty and then Pages = 0 and then Entries = 0,
         "empty groups timeline validates");

      for Number in 1 .. 20 loop
         Apply_Upsert
           (Groups_Target, Number, Number, "rotation-" & Order_Key (Number),
            "rotation-" & Order_Key (Number), Mutation_Applied,
            "groups item" & Natural'Image (Number));
      end loop;

      Read_Head (Groups_Target, Page, Read_Result);
      Check (Read_Result = Page_Read, "read full groups head");
      if Read_Result = Page_Read then
         Check (Strict_Natural_Field (Page, "count") = 20,
                "twentieth item fills head without rotation");
         Check (Strict_String_Field (Page, "next_page") = "",
                "full unrotated head has no next page");
      end if;

      Apply_Upsert
        (Groups_Target, 21, 21, "rotation-21", "rotation-21",
         Mutation_Applied, "twenty-first item");

      Read_Head (Groups_Target, Page, Read_Result);
      Check (Read_Result = Page_Read, "read rotated groups head");
      if Read_Result = Page_Read then
         Check (Strict_Natural_Field (Page, "count") = 1,
                "twenty-first item creates one-item head");
         Check (Strict_String_Field (Page, "page_id") = Order_Key (21),
                "new head page id is newest entry key");
         Next_ID := To_Unbounded_String (Strict_String_Field (Page, "next_page"));
         Check (To_String (Next_ID) = Order_Key (20),
                "new head points to archived full head's newest upper bound");
      end if;

      if To_String (Next_ID) /= "" then
         Read_Page (Groups_Target, To_String (Next_ID), Archive, Read_Result);
         Check (Read_Result = Page_Read, "read rotated archive");
         if Read_Result = Page_Read then
            Check (Strict_Natural_Field (Archive, "count") = 20,
                   "rotated archive retains twenty items");
            Check (Strict_String_Field (Archive, "page_id") = To_String (Next_ID),
                   "archive page id matches reference");
            Check (Strict_String_Field (Archive, "newest_key") = Order_Key (20),
                   "archive newest key preserved");
            Check (Strict_String_Field (Archive, "oldest_key") = Order_Key (1),
                   "archive oldest key preserved");
         end if;
      end if;

      Read_Page (Groups_Target, "bad-page-id", Archive, Read_Result);
      Check (Read_Result = Read_Invalid_Page_ID,
             "read rejects invalid page id");
      Read_Page (Groups_Target, Order_Key (999), Archive, Read_Result);
      Check (Read_Result = Page_Not_Found, "read reports absent valid page");

      Validate_Timeline (Groups_Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Valid and then Pages = 2 and then Entries = 21,
         "rotated groups chain validates with exact counts");
   end Check_Rotation;

   procedure Check_Replacement_Byte_Ceiling
     (Target : Delivery_Target)
   is
      Large_Filler : constant Positive := 99_870;
      Projection   : Stabbypossum_JSON.Value;
      Mutation     : Timeline_Mutation;
      Decode       : Decode_Status;
      Applied      : Apply_Status;
      Page         : Stabbypossum_JSON.Value;
      Read_Result  : Read_Status;
      Original_Page : Unbounded_String;
      Pages        : Natural;
      Entries      : Natural;
      Validation   : Validation_Status;
   begin
      for Number in 1 .. 18 loop
         Projection :=
           (if Number = 1
            then Capacity_Projection ("capacity-1", 1)
            else Capacity_Projection
              ("capacity-" & Positive'Image (Number), Large_Filler));
         Create_Mutation
           (Target          => Target,
            Operation       => Upsert_Operation,
            Entry_Key       => Order_Key (Number),
            Mutation_Key    => Order_Key (Number),
            Entry_ID        => Padded_Identity ("entry", Number),
            Object_ID       => Padded_Identity ("object", Number),
            Revision        => Projection_Digest (Projection),
            Projection_Type => Status_Projection,
            Projection      => Projection,
            Result          => Mutation,
            Status          => Decode);
         Check (Decode = Decode_OK, "capacity fixture decode");
         if Decode = Decode_OK then
            Apply (Target, Mutation, Applied);
            Check (Applied = Mutation_Applied, "capacity fixture apply");
         end if;
      end loop;

      Read_Head (Target, Page, Read_Result);
      Check (Read_Result = Page_Read, "large timeline page remains readable");
      if Read_Result = Page_Read then
         Check
           (Strict_Natural_Field (Page, "count") = 18,
            "capacity fixture begins in one page");
         Check
           (String'(Write (Page))'Length > 524_288,
            "timeline-page scanner accepts pages above spool-control limit");
         Original_Page :=
           To_Unbounded_String (Write (Page));
      end if;

      Projection := Capacity_Projection ("capacity-1-updated", Large_Filler);
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Order_Key (1),
         Mutation_Key    => Order_Key (100),
         Entry_ID        => Padded_Identity ("entry", 1),
         Object_ID       => Padded_Identity ("object", 1),
         Revision        => Projection_Digest (Projection),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "large replacement decode");
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check
           (Applied = Apply_Invalid_Mutation,
            "replacement over byte ceiling is terminal, not retryable IO");
      end if;

      Read_Head (Target, Page, Read_Result);
      Check (Read_Result = Page_Read, "rejected replacement head readable");
      if Read_Result = Page_Read then
         Check
           (To_String (Original_Page) =
              String'(Write (Page)),
            "rejected oversized replacement performs no write");
      end if;

      Validate_Timeline (Target, Pages, Entries, Validation);
      Check
        (Validation = Timeline_Valid and then Pages = 1 and then Entries = 18,
         "rejected oversized replacement preserves valid timeline");
   end Check_Replacement_Byte_Ceiling;

   procedure Check_Durable_Entry_Key_Reservations
     (Target       : Delivery_Target;
      Storage_Root : String)
   is
      Key : Unbounded_String;
      First_Key : Unbounded_String;
      Reservation : Entry_Key_Reservation_Status;
      Mutation : Timeline_Mutation;
      Decode : Decode_Status;
      Applied : Apply_Status;
      Records : Natural := 0;
      Recovery : Journal_Recovery_Status;
   begin
      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/a",
         "https://remote.example/objects/a", Order_Key (100),
         Key, Reservation);
      Check
        (Reservation = Entry_Key_Reserved
         and then To_String (Key) = Order_Key (100),
         "first entry-key reservation uses suggested key");
      First_Key := Key;

      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/a",
         "https://remote.example/objects/a", Order_Key (90),
         Key, Reservation);
      Check
        (Reservation = Entry_Key_Reservation_Reused
         and then Key = First_Key,
         "entry-key reservation retry reuses durable key");

      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/b",
         "https://remote.example/objects/b", Order_Key (100),
         Key, Reservation);
      Check
        (Reservation = Entry_Key_Reserved
         and then To_String (Key) = Order_Key (100, "001"),
         "frontier prevents same-parent entry-key collision");

      Make_Upsert
        (Target, 200, 200, "reservation-high-water", "high-water",
         Mutation, Decode);
      Check (Decode = Decode_OK, "reservation high-water decode");
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check
           (Applied = Mutation_Applied,
            "reservation high-water journal apply");
      end if;

      Reserve_Entry_Key
        (Target,
         "https://remote.example/entries/reservation-high-water",
         "https://remote.example/objects/reservation-high-water",
         Order_Key (999), Key, Reservation);
      Check
        (Reservation = Entry_Key_Reservation_Reused
         and then To_String (Key) = Order_Key (200),
         "locked reservation recheck reuses an applied journal binding");
      Reserve_Entry_Key
        (Target,
         "https://remote.example/entries/reservation-high-water",
         "https://remote.example/objects/not-high-water",
         Order_Key (999), Key, Reservation);
      Check
        (Reservation = Entry_Key_Reservation_Corrupt
         and then Length (Key) = 0,
         "locked reservation recheck rejects object identity rebinding");

      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/c",
         "https://remote.example/objects/c", Order_Key (150),
         Key, Reservation);
      Check
        (Reservation = Entry_Key_Reserved
         and then To_String (Key) = Order_Key (200, "001"),
         "reservation advances beyond durable journal high-water");

      Recover_Journal (Target, Records, Recovery);
      Check
        (Recovery = Journal_Recovery_Ready and then Records = 1,
         "reservation target journal recovers");
      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/a",
         "https://remote.example/objects/a", Order_Key (50),
         Key, Reservation);
      Check
        (Reservation = Entry_Key_Reservation_Reused
         and then Key = First_Key,
         "entry-key reservation retry survives journal recovery");
      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/d",
         "https://remote.example/objects/d", Order_Key (100),
         Key, Reservation);
      Check
        (Reservation = Entry_Key_Reserved
         and then To_String (Key) = Order_Key (200, "002"),
         "persisted reservation frontier survives recovery");

      declare
         Crash_Entry_ID : constant String :=
           "https://remote.example/reservations/crash-gap";
         Crash_Digest : constant GNAT.SHA256.Message_Digest :=
           GNAT.SHA256.Digest (Crash_Entry_ID);
         Crash_Path : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose
                (Ada.Directories.Compose
                   (Storage_Root, "local-delivery-reservations-v1"),
                 "home"),
              "entry-" & String (Crash_Digest) & ".json");
      begin
         --  Materialize then remove only the identity mapping while retaining
         --  the durable frontier.  This is the exact on-disk state left by an
         --  interruption after the frontier commit and before the mapping
         --  rename becomes durable.
         Reserve_Entry_Key
           (Target, Crash_Entry_ID,
            "https://remote.example/objects/crash-gap", Order_Key (250),
            Key, Reservation);
         Check
           (Reservation = Entry_Key_Reserved
            and then To_String (Key) = Order_Key (250),
            "reservation interruption fixture commits its frontier");
         Stabbypossum_FS.Delete_File (Crash_Path);
         Recover_Journal (Target, Records, Recovery);
         Check
           (Recovery = Journal_Recovery_Ready and then Records = 1,
            "reservation interruption journal recovers");
         Reserve_Entry_Key
           (Target, Crash_Entry_ID,
            "https://remote.example/objects/crash-gap", Order_Key (250),
            Key, Reservation);
         Check
           (Reservation = Entry_Key_Reserved
            and then To_String (Key) = Order_Key (250, "001"),
            "orphan frontier leaves a gap and is never reused after recovery");
      end;

      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/sequence-fff",
         "https://remote.example/objects/sequence-fff",
         Order_Key (300, "FFF"), Key, Reservation);
      Check
        (Reservation = Entry_Key_Reserved
         and then To_String (Key) = Order_Key (300, "FFF"),
         "reservation accepts the final sequence of a later timestamp");
      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/sequence-rollover",
         "https://remote.example/objects/sequence-rollover",
         Order_Key (300, "FFF"), Key, Reservation);
      Check
        (Reservation = Entry_Key_Reserved
         and then To_String (Key) = Order_Key (301),
         "reservation sequence rollover advances the timestamp");

      Reserve_Entry_Key
        (Target, "https://remote.example/reservations/a",
         "https://remote.example/objects/not-a", Order_Key (300),
         Key, Reservation);
      Check
        (Reservation = Entry_Key_Reservation_Corrupt
         and then Length (Key) = 0,
         "reservation identity rebinding fails closed");
   end Check_Durable_Entry_Key_Reservations;

begin
   if Ada.Command_Line.Argument_Count /= 1 then
      Ada.Text_IO.Put_Line
        ("usage: stabbypossum_local_delivery_phase_three_selftest <temp-root>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   declare
      Root : constant String := Ada.Command_Line.Argument (1);
      Federated_Root : constant String :=
        Ada.Directories.Compose (Root, "federated-store");
      User_Root : constant String :=
        Ada.Directories.Compose (Root, "user-store");
      Capacity_Root : constant String :=
        Ada.Directories.Compose (Root, "capacity-store");
      IO_Root : constant String :=
        Ada.Directories.Compose (Root, "io-failure-store");
      No_Replace_Root : constant String :=
        Ada.Directories.Compose (Root, "no-replace-store");
      Incomplete_Root : constant String :=
        Ada.Directories.Compose (Root, "incomplete-store");
      Reservation_Root : constant String :=
        Ada.Directories.Compose (Root, "reservation-store");
      Lazy_Empty_Root : constant String :=
        Ada.Directories.Compose (Root, "purge-lazy-empty-store");
      Lazy_Corrupt_Root : constant String :=
        Ada.Directories.Compose (Root, "purge-lazy-corrupt-store");
      Config : Stabbypossum_Server_Config.Server_Config := (others => <>);
      User   : Stabbypossum_Storage.User := (others => <>);
      Capacity_User : Stabbypossum_Storage.User := (others => <>);
      IO_User : Stabbypossum_Storage.User := (others => <>);
      No_Replace_User : Stabbypossum_Storage.User := (others => <>);
      Incomplete_User : Stabbypossum_Storage.User := (others => <>);
      Reservation_User : Stabbypossum_Storage.User := (others => <>);
      Lazy_Empty_User : Stabbypossum_Storage.User := (others => <>);
      Lazy_Corrupt_User : Stabbypossum_Storage.User := (others => <>);
      Empty_Config : constant Stabbypossum_Server_Config.Server_Config := (others => <>);
   begin
      Ada.Directories.Create_Path (Federated_Root);
      Ada.Directories.Create_Path (User_Root);
      Ada.Directories.Create_Path (Capacity_Root);
      Ada.Directories.Create_Path (IO_Root);
      Ada.Directories.Create_Path (No_Replace_Root);
      Ada.Directories.Create_Path (Incomplete_Root);
      Ada.Directories.Create_Path (Reservation_Root);
      Ada.Directories.Create_Path (Lazy_Empty_Root);
      Ada.Directories.Create_Path (Lazy_Corrupt_Root);
      Config.Basedir := To_Unbounded_String (Federated_Root);
      User.UID := To_Unbounded_String ("alice");
      User.Basedir := To_Unbounded_String (User_Root);
      Capacity_User.UID := To_Unbounded_String ("capacity");
      Capacity_User.Basedir := To_Unbounded_String (Capacity_Root);
      IO_User.UID := To_Unbounded_String ("io-failure");
      IO_User.Basedir := To_Unbounded_String (IO_Root);
      No_Replace_User.UID := To_Unbounded_String ("no-replace");
      No_Replace_User.Basedir := To_Unbounded_String (No_Replace_Root);
      Incomplete_User.UID := To_Unbounded_String ("incomplete");
      Incomplete_User.Basedir := To_Unbounded_String (Incomplete_Root);
      Reservation_User.UID := To_Unbounded_String ("reservation");
      Reservation_User.Basedir := To_Unbounded_String (Reservation_Root);
      Lazy_Empty_User.UID := To_Unbounded_String ("purge-lazy-empty");
      Lazy_Empty_User.Basedir := To_Unbounded_String (Lazy_Empty_Root);
      Lazy_Corrupt_User.UID := To_Unbounded_String ("purge-lazy-corrupt");
      Lazy_Corrupt_User.Basedir := To_Unbounded_String (Lazy_Corrupt_Root);

      declare
         Federated : constant Delivery_Target := Federated_Target (Config);
         Home      : constant Delivery_Target :=
           User_Target (User, Home_Timeline);
         Notifications : constant Delivery_Target :=
           User_Target (User, Notifications_Timeline);
         Groups      : constant Delivery_Target :=
           User_Target (User, Groups_Timeline);
         Authored  : constant Delivery_Target :=
           User_Target (User, Authored_Timeline);
         Capacity  : constant Delivery_Target :=
           User_Target (Capacity_User, Home_Timeline);
         IO_Failure : constant Delivery_Target :=
           User_Target (IO_User, Home_Timeline);
         No_Replace : constant Delivery_Target :=
           User_Target (No_Replace_User, Groups_Timeline);
         Incomplete : constant Delivery_Target :=
           User_Target (Incomplete_User, Home_Timeline);
         Reservation_Target : constant Delivery_Target :=
           User_Target (Reservation_User, Home_Timeline);
         Lazy_Empty : constant Delivery_Target :=
           User_Target (Lazy_Empty_User, Home_Timeline);
         Lazy_Corrupt : constant Delivery_Target :=
           User_Target (Lazy_Corrupt_User, Home_Timeline);
         Invalid   : constant Delivery_Target :=
           Federated_Target (Empty_Config);

         procedure Recover_Empty_Journal
           (Target : Delivery_Target;
            Label  : String)
         is
            Count  : Natural;
            Result : Journal_Recovery_Status;
         begin
            Recover_Journal (Target, Count, Result);
            Check
              (Result = Journal_Recovery_Empty and then Count = 0,
               Label & " journal ready");
         end Recover_Empty_Journal;
      begin
         Check (Is_Valid (Federated), "federated target valid");
         Check (Is_Valid (Home), "home target valid");
         Check (Is_Valid (Notifications), "notifications target valid");
         Check (Is_Valid (Groups), "groups target valid");
         Check (Is_Valid (Authored), "authored target valid");
         Check (not Is_Valid (Invalid), "empty federated target invalid");
         declare
            Reference : Stabbypossum_Local_Delivery_Purge.Reference_Status;
            Entry_Key : Unbounded_String;
            Mutation_Key : Unbounded_String;
            Delete_Status :
              Stabbypossum_Local_Delivery_Purge.Delete_Preparation_Status;
            Age_Status :
              Stabbypossum_Local_Delivery_Purge.Membership_Age_Status;
            Timeline_Mutation_Value : Timeline_Mutation;
            Decode : Decode_Status;
            Applied : Apply_Status;
            Epoch : constant Ada.Calendar.Time :=
              Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
            Corrupt_Journal : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose
                   (Lazy_Corrupt_Root, "local-delivery-journal-v1"),
                 "home");
            Corrupt_File : constant String :=
              Ada.Directories.Compose (Corrupt_Journal, "unexpected.entry");
            Mutation : Stabbypossum_FS.Mutation_Status;
         begin
            --  Maintenance may be the first consumer of an otherwise empty
            --  target.  A complete missing journal is definitive absence,
            --  not an operational error which pins all canonical objects.
            Stabbypossum_Local_Delivery_Purge.Probe_Object
              (Lazy_Empty, "https://remote.example/objects/not-present",
               Reference);
            Check
              (Reference =
                 Stabbypossum_Local_Delivery_Purge.Reference_Absent,
               "purge lazily recovers an empty journal as absent");
            Stabbypossum_Local_Delivery_Purge.Prepare_Delete
              (Lazy_Empty, "https://remote.example/objects/not-present",
               Entry_Key, Mutation_Key, Delete_Status);
            Check
              (Delete_Status =
                 Stabbypossum_Local_Delivery_Purge.Delete_Not_Found,
               "purge lazy empty journal has no delete to publish");

            Make_Upsert
              (Lazy_Empty, 100, 100, "purge-age", "purge-age",
               Timeline_Mutation_Value, Decode);
            Check (Decode = Decode_OK, "purge age fixture decodes");
            if Decode = Decode_OK then
               Apply (Lazy_Empty, Timeline_Mutation_Value, Applied);
               Check
                 (Applied = Mutation_Applied,
                  "purge age fixture applies");
            end if;
            Stabbypossum_Local_Delivery_Purge.Probe_Membership_Age
              (Lazy_Empty, "https://remote.example/objects/purge-age",
               Epoch, Age_Status);
            Check
              (Age_Status =
                 Stabbypossum_Local_Delivery_Purge.Membership_Fresh,
               "purge age uses fresh membership order key");
            Stabbypossum_Local_Delivery_Purge.Probe_Membership_Age
              (Lazy_Empty, "https://remote.example/objects/purge-age",
               Epoch + 1.0, Age_Status);
            Check
              (Age_Status =
                 Stabbypossum_Local_Delivery_Purge.Membership_Expired,
               "purge age expires from membership order key");

            Create_Mutation
              (Target          => Lazy_Empty,
               Operation       => Delete_Operation,
               Entry_Key       => Order_Key (100),
               Mutation_Key    => Order_Key (101),
               Entry_ID        =>
                 "https://remote.example/entries/purge-age",
               Object_ID       =>
                 "https://remote.example/objects/purge-age",
               Revision        => "",
               Projection_Type => Status_Projection,
               Projection      => Create_Object,
               Result          => Timeline_Mutation_Value,
               Status          => Decode);
            Check (Decode = Decode_OK, "purge tombstone fixture decodes");
            if Decode = Decode_OK then
               Apply (Lazy_Empty, Timeline_Mutation_Value, Applied);
               Check
                 (Applied = Mutation_Applied,
                  "purge tombstone fixture applies");
            end if;
            Stabbypossum_Local_Delivery_Purge.Probe_Object
              (Lazy_Empty,
               "https://remote.example/objects/purge-age",
               Reference);
            Check
              (Reference = Stabbypossum_Local_Delivery_Purge.Reference_Absent,
               "purge reference probe treats latest tombstone as absent");
            Stabbypossum_Local_Delivery_Purge.Probe_Membership_Age
              (Lazy_Empty,
               "https://remote.example/objects/purge-age",
               Epoch,
               Age_Status);
            Check
              (Age_Status = Stabbypossum_Local_Delivery_Purge.Membership_Absent,
               "purge age treats latest tombstone as absent");
            Stabbypossum_Local_Delivery_Purge.Prepare_Delete
              (Lazy_Empty,
               "https://remote.example/objects/purge-age",
               Entry_Key,
               Mutation_Key,
               Delete_Status);
            Check
              (Delete_Status = Stabbypossum_Local_Delivery_Purge.Delete_Not_Found,
               "purge does not republish a tombstone for deleted membership");

            Ada.Directories.Create_Path (Corrupt_Journal);
            Stabbypossum_FS.Write_Durable_New_Storage_File_Under
              (Root   => Lazy_Corrupt_Root,
               Path   => Corrupt_File,
               Value  => "not-a-journal-record",
               Status => Mutation);
            Check
              (Mutation = Stabbypossum_FS.Mutation_Succeeded,
               "purge corrupt journal fixture written");
            Stabbypossum_Local_Delivery_Purge.Probe_Object
              (Lazy_Corrupt, "https://remote.example/objects/not-present",
               Reference);
            Check
              (Reference =
                 Stabbypossum_Local_Delivery_Purge.Reference_Indeterminate,
               "purge retains object when lazy journal recovery is corrupt");
            Stabbypossum_Local_Delivery_Purge.Prepare_Delete
              (Lazy_Corrupt, "https://remote.example/objects/not-present",
               Entry_Key, Mutation_Key, Delete_Status);
            Check
              (Delete_Status =
                 Stabbypossum_Local_Delivery_Purge.Delete_Indeterminate,
               "purge refuses delete after corrupt lazy journal recovery");
            Stabbypossum_Local_Delivery_Purge.Probe_Membership_Age
              (Lazy_Corrupt, "https://remote.example/objects/not-present",
               Epoch, Age_Status);
            Check
              (Age_Status = Stabbypossum_Local_Delivery_Purge
                 .Membership_Age_Indeterminate,
               "purge age remains indeterminate after corrupt recovery");
         end;
         Recover_Empty_Journal (Federated, "federated");
         Recover_Empty_Journal (Home, "home");
         Recover_Empty_Journal (Notifications, "notifications");
         Recover_Empty_Journal (Groups, "groups");
         Recover_Empty_Journal (Authored, "authored");
         Recover_Empty_Journal (Capacity, "capacity");
         Recover_Empty_Journal (IO_Failure, "io failure");
         Recover_Empty_Journal (No_Replace, "no replace");
         Recover_Empty_Journal (Incomplete, "incomplete");
         Recover_Empty_Journal (Reservation_Target, "reservation");
         Check
           (not Is_Valid (User_Target (User, Federated_Timeline)),
            "user cannot construct federated target");

         Check_Decode_Rejections (Home, Notifications, Invalid);
         Check_Projection_Boundaries (Home);
         Check_Mutation_Semantics (Home, Federated, Authored);
         Check_Rotation (Groups);
         Check_Replacement_Byte_Ceiling (Capacity);
         Check_Read_Failure_Distinction (IO_Failure, IO_Root);
         Check_Archive_No_Replace (No_Replace, No_Replace_Root);
         Check_Incomplete_Chain_No_Append (Incomplete, Incomplete_Root);
         Check_Durable_Entry_Key_Reservations
           (Reservation_Target, Reservation_Root);
      end;
   exception
      when Error : others =>
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line
           ("FAIL: unexpected exception: " &
            Ada.Exceptions.Exception_Information (Error));
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("local delivery phase-three self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("local delivery phase-three self-test failed:" &
         Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Local_Delivery_Phase_Three_Selftest;
