with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_FS;
with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Local_Delivery_State;

procedure Stabbypossum_Local_Delivery_State_Selftest is
   package H renames Stabbypossum_Local_Delivery_Helpers;
   package S renames Stabbypossum_Local_Delivery_State;
   use type S.Read_Status;
   use type S.Write_Status;
   use type S.Activation_Status;
   use type H.Mutation_Operation;
   Base : constant String := Ada.Command_Line.Argument (1);
   Verify_Only : constant Boolean := Ada.Command_Line.Argument_Count = 2;
   Target : constant S.State_Target := S.Create_Target (Base, H.Federated_Timeline, "");
   Read_Result : S.Read_Status;
   Write_Result : S.Write_Status;
   Active_Result : S.Activation_Status;
   Meta : S.Entry_Metadata;
   Target_Meta : S.Target_Metadata;
   Value : Stabbypossum_JSON.Value;
   Count : Natural;

   function Number (N : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));

   function Key (N : Natural) return String is
      Numerals : constant String := Number (N);
   begin
      return String'[1 .. 16 - Numerals'Length => '0'] & Numerals & "-000";
   end Key;

   function ID (N : Natural) return String is
     ("https://state.example/entries/" & Number (N));

   function Object_ID (N : Natural) return String is
     ("https://state.example/objects/" & Number (N));

   procedure Make_Record
     (N : Natural; Object_Number : Natural; Mutation_Number : Natural;
      Document : out Stabbypossum_JSON.Value; Metadata : out S.Entry_Metadata)
   is
      Mutation : Stabbypossum_JSON.Value := Create_Object;
      Projection : Stabbypossum_JSON.Value := Create_Object;
      Revision : Unbounded_String;
   begin
      Stabbypossum_JSON.Set_Field (Projection, "id", Object_ID (Object_Number));
      Stabbypossum_JSON.Set_Field (Projection, "content", "disk state regression");
      Revision := To_Unbounded_String
        (GNAT.SHA256.Digest (Write (Projection)));
      Stabbypossum_JSON.Set_Field (Mutation, "schema", Integer'(1));
      Stabbypossum_JSON.Set_Field (Mutation, "owner", "");
      Stabbypossum_JSON.Set_Field (Mutation, "operation", "upsert");
      Stabbypossum_JSON.Set_Field (Mutation, "timeline", H.Timeline_Name (H.Federated_Timeline));
      Stabbypossum_JSON.Set_Field (Mutation, "entry_key", Key (N));
      Stabbypossum_JSON.Set_Field (Mutation, "mutation_key", Key (Mutation_Number));
      Stabbypossum_JSON.Set_Field (Mutation, "entry_id", ID (N));
      Stabbypossum_JSON.Set_Field (Mutation, "object_id", Object_ID (Object_Number));
      Stabbypossum_JSON.Set_Field (Mutation, "revision", To_String (Revision));
      Stabbypossum_JSON.Set_Field (Mutation, "projection_kind", "status");
      Stabbypossum_JSON.Set_Field (Mutation, "projection", Projection);
      Document := Create_Object;
      Stabbypossum_JSON.Set_Field (Document, "schema", Integer'(1));
      Stabbypossum_JSON.Set_Field (Document, "accounting_generation", N);
      Stabbypossum_JSON.Set_Field (Document, "journal_count_after", N);
      Stabbypossum_JSON.Set_Field (Document, "live_count_after", N);
      Stabbypossum_JSON.Set_Field (Document, "high_water_after", Key (N));
      Stabbypossum_JSON.Set_Field (Document, "mutation", Mutation);
      Metadata :=
        (Entry_ID => To_Unbounded_String (ID (N)),
         Object_ID => To_Unbounded_String (Object_ID (Object_Number)),
         Entry_Key => To_Unbounded_String (Key (N)),
         Mutation_Key => To_Unbounded_String (Key (Mutation_Number)),
         Revision => Revision,
         Operation => H.Upsert_Operation,
         Accounting_Generation => N, Journal_Count_After => N,
         Live_Count_After => N, High_Water_After => To_Unbounded_String (Key (N)),
         Ambiguous => False, Valid => True);
   end Make_Record;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         raise Program_Error with Label;
      end if;
   end Check;
begin
   Check (S.Is_Valid (Target), "valid target");
   if Verify_Only then
      S.Activation (Target, Active_Result);
      Check (Active_Result = S.State_Active, "restart ACTIVE");
   else
      Target_Meta :=
        (Generation => 1, Journal_Count => 0, Live_Count => 0,
         High_Water => Null_Unbounded_String, Valid => True);
      S.Write_Target_Metadata (Target, Target_Meta, Write_Result);
      Check (Write_Result = S.State_Written, "initial target metadata");
      S.Activate (Target, Write_Result);
      Check (Write_Result = S.State_Written, "activation");
      Make_Record (1, 1, 10, Value, Meta);
      declare
         Mutation : Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Value, "mutation");
      begin
         Stabbypossum_JSON.Set_Field (Mutation, "projection", Stabbypossum_JSON.Create_Null);
         Stabbypossum_JSON.Set_Field (Value, "mutation", Mutation);
      end;
      S.Write_Record (Target, Value, Meta, Write_Result);
      Check (Write_Result = S.State_Write_Invalid, "writer rejects unreadable projection");
      Make_Record (1, 1, 10, Value, Meta);
      S.Write_Record (Target, Value, Meta, Write_Result);
      Check (Write_Result = S.State_Written, "first point record");
      S.Write_Record (Target, Value, Meta, Write_Result);
      Check (Write_Result = S.State_Already_Current, "exact repeat");
      Make_Record (1, 1, 9, Value, Meta);
      S.Write_Record (Target, Value, Meta, Write_Result);
      Check (Write_Result = S.State_Write_Conflict, "stale cannot overwrite");
      S.Lookup (Target, ID (1), "", Meta, Read_Result);
      Check (Read_Result = S.State_Found and then To_String (Meta.Mutation_Key) = Key (10),
             "stale preserved current point");
      S.Lookup_Key (Target, Key (1), Meta, Read_Result);
      Check (Read_Result = S.State_Found and then To_String (Meta.Entry_ID) = ID (1), "key lookup");
      S.Lookup (Target, "", Object_ID (1), Meta, Read_Result);
      Check (Read_Result = S.State_Found, "object lookup");
      Make_Record (2, 1, 20, Value, Meta);
      S.Write_Record (Target, Value, Meta, Write_Result);
      Check (Write_Result = S.State_Written, "second binding same object");
      S.Lookup (Target, "", Object_ID (1), Meta, Read_Result);
      Check (Read_Result = S.State_Invalid, "ambiguous object failclosed");
      S.Lookup (Target, ID (1), "", Meta, Read_Result);
      Check (Read_Result = S.State_Found, "exact identity still readable");
      declare
         Alias : Stabbypossum_JSON.Value := Create_Object;
         Alias_Path : constant String := Base & "/local-delivery-state-v1/"
           & H.Timeline_Name (H.Federated_Timeline) & "/keys/key-" & Key (1) & ".json";
      begin
         Stabbypossum_JSON.Set_Field (Alias, "schema", Integer'(1));
         Stabbypossum_JSON.Set_Field (Alias, "entry_key", Key (1));
         Stabbypossum_JSON.Set_Field (Alias, "entry_id", ID (2));
         Check (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                (Base, Alias_Path, Write (Alias)), "wrong key binding fixture");
         S.Lookup_Key (Target, Key (1), Meta, Read_Result);
         Check (Read_Result = S.State_Invalid, "key lookup validates resolved entry key");
         Stabbypossum_JSON.Set_Field (Alias, "entry_id", ID (1));
         Check (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                (Base, Alias_Path, Write (Alias)), "restore test key binding");
      end;
      S.Rebuild_Target_Metadata (Target, Count, Target_Meta, Read_Result);
      Check (Read_Result = S.State_Found and then Count = 2 and then Target_Meta.Live_Count = 2,
             "rebuild counts latest records");
      S.Write_Pending (Target, Value, Write_Result);
      Check (Write_Result = S.State_Written, "pending write");
      S.Read_Pending (Target, Value, Read_Result);
      Check (Read_Result = S.State_Found, "pending read");
      S.Clear_Pending (Target, Write_Result);
      Check (Write_Result = S.State_Written, "pending clear");
      S.Read_Pending (Target, Value, Read_Result);
      Check (Read_Result = S.State_Missing, "pending absent after clear");
      for N in 3 .. 3_000 loop
         Make_Record (N, N, N * 10, Value, Meta);
         S.Write_Record (Target, Value, Meta, Write_Result);
         Check (Write_Result = S.State_Written, "churn point " & Number (N));
      end loop;
      S.Rebuild_Target_Metadata (Target, Count, Target_Meta, Read_Result);
      Check (Read_Result = S.State_Found and then Count = 3_000
             and then Target_Meta.Live_Count = 3_000, "churn count");
      Make_Record (3_000, 3_000, 30_001, Value, Meta);
      declare
         Mutation : Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Value, "mutation");
      begin
         Stabbypossum_JSON.Set_Field (Mutation, "operation", "delete");
         Stabbypossum_JSON.Set_Field (Mutation, "revision", "");
         Stabbypossum_JSON.Set_Field (Mutation, "projection", Create_Object);
         Stabbypossum_JSON.Set_Field (Value, "mutation", Mutation);
         Stabbypossum_JSON.Set_Field (Value, "live_count_after", Natural'(2_999));
         Meta.Operation := H.Delete_Operation;
         Meta.Revision := Null_Unbounded_String;
         Meta.Live_Count_After := 2_999;
      end;
      S.Write_Record (Target, Value, Meta, Write_Result);
      Check (Write_Result = S.State_Written, "durable tombstone");
      Make_Record (3_000, 3_000, 30_000, Value, Meta);
      S.Write_Record (Target, Value, Meta, Write_Result);
      Check (Write_Result = S.State_Write_Conflict, "stale upsert cannot replace tombstone");
      declare
         Collision_ID : constant String := ID (4_000);
         Collision_Path : constant String := Base & "/local-delivery-state-v1/"
           & H.Timeline_Name (H.Federated_Timeline) & "/entries/entry-"
           & GNAT.SHA256.Digest (Collision_ID) & ".json";
      begin
         Make_Record (1, 1, 10, Value, Meta);
         Check (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                (Base, Collision_Path, Write (Value)), "collision fixture");
         Make_Record (4_000, 4_000, 40_000, Value, Meta);
         S.Write_Record (Target, Value, Meta, Write_Result);
         Check (Write_Result = S.State_Write_Conflict, "raw identity collision rejects overwrite");
         S.Read_Record (Target, Collision_ID, Value, Meta, Read_Result);
         Check (Read_Result = S.State_Invalid, "raw identity mismatch rejects read");
         Check (Stabbypossum_FS.Durable_Delete_Storage_File_Under (Base, Collision_Path),
                "remove test corruption");
      end;
   end if;
   S.Lookup (Target, ID (1), "", Meta, Read_Result);
   Check (Read_Result = S.State_Found, "oldest direct record");
   S.Lookup (Target, ID (1_500), "", Meta, Read_Result);
   Check (Read_Result = S.State_Found, "middle direct record");
   S.Lookup_Key (Target, Key (3_000), Meta, Read_Result);
   Check (Read_Result = S.State_Found and then To_String (Meta.Entry_ID) = ID (3_000),
          "latest direct record " & S.Read_Status'Image (Read_Result)
          & " entry=" & To_String (Meta.Entry_ID));
   Check (Meta.Operation = H.Delete_Operation, "tombstone survives process restart");
   Ada.Text_IO.Put_Line ("local delivery disk state selftest: PASS");
end Stabbypossum_Local_Delivery_State_Selftest;
