with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_FS;
with Stabbypossum_Log;
package body Stabbypossum_Local_Delivery_State is
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_FS.Bounded_Read_Status;
   use type Stabbypossum_FS.Mutation_Status;
   use type Stabbypossum_FS.Path_Probe_Status;
   use type Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;

   State_Schema : constant Positive := 1;
   Max_State_Record_Bytes : constant Positive :=
     Stabbypossum_Local_Delivery_Helpers.Max_Journal_Record_Bytes + 4_096;
   Max_Small_Record_Bytes : constant Positive := 32_768;

   Null_Metadata : constant Entry_Metadata :=
     (Entry_ID              => Null_Unbounded_String,
      Object_ID             => Null_Unbounded_String,
      Entry_Key             => Null_Unbounded_String,
      Mutation_Key          => Null_Unbounded_String,
      Revision              => Null_Unbounded_String,
      Operation             =>
        Stabbypossum_Local_Delivery_Helpers.Delete_Operation,
      Accounting_Generation => 0,
      Journal_Count_After => 0,
      Live_Count_After      => 0,
      High_Water_After      => Null_Unbounded_String,
      Ambiguous             => False,
      Valid                 => False);

   function Digest (Value : String) return String is
     (GNAT.SHA256.Digest (Value));

   function Version_Root (Target : State_Target) return String is
     (Ada.Directories.Compose
        (To_String (Target.Storage_Root), "local-delivery-state-v1"));

   function State_Root (Target : State_Target) return String is
   begin
      return Ada.Directories.Compose
        (Version_Root (Target),
         Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Target.Timeline));
   end State_Root;

   function Entries_Root (Target : State_Target) return String is
     (Ada.Directories.Compose (State_Root (Target), "entries"));

   function Objects_Root (Target : State_Target) return String is
     (Ada.Directories.Compose (State_Root (Target), "objects"));

   function Keys_Root (Target : State_Target) return String is
     (Ada.Directories.Compose (State_Root (Target), "keys"));

   function Entry_Path (Target : State_Target; Entry_ID : String) return String is
     (Ada.Directories.Compose
        (Entries_Root (Target), "entry-" & Digest (Entry_ID) & ".json"));

   function Object_Path
     (Target : State_Target; Object_ID : String) return String
   is
     (Ada.Directories.Compose
        (Objects_Root (Target), "object-" & Digest (Object_ID) & ".json"));

   function Key_Path (Target : State_Target; Entry_Key : String) return String is
     (Ada.Directories.Compose
        (Keys_Root (Target), "key-" & Entry_Key & ".json"));

   function Meta_Path (Target : State_Target) return String is
     (Ada.Directories.Compose (State_Root (Target), "meta.json"));

   function Pending_Path (Target : State_Target) return String is
     (Ada.Directories.Compose (State_Root (Target), "pending.json"));

   function Active_Path (Target : State_Target) return String is
     (Ada.Directories.Compose (State_Root (Target), "ACTIVE"));

   function Create_Target
     (Storage_Root : String;
      Timeline     : Timeline_Kind;
      Owner        : String) return State_Target
   is
      Valid : constant Boolean := Storage_Root /= ""
        and then Stabbypossum_Local_Delivery_Helpers.Valid_Owner
          (Timeline, Owner);
   begin
      return
        (Storage_Root => To_Unbounded_String (Storage_Root),
         Timeline     => Timeline,
         Owner        => To_Unbounded_String (Owner),
         Valid        => Valid);
   end Create_Target;

   function Is_Valid (Target : State_Target) return Boolean is
     (Target.Valid);


   function State_Field_Set_Valid (Value : Stabbypossum_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Item : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Item);
      begin
         if Name not in
           "schema" | "accounting_generation" | "journal_count_after" |
           "live_count_after" | "high_water_after" | "mutation"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      if Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.Object_Value
        or else Field_Count (Value) /= 6
      then
         return False;
      end if;
      Stabbypossum_JSON.Iterate (Value, Check_Field'Access);
      return Valid;
   end State_Field_Set_Valid;

   function Mutation_Field_Set_Valid (Value : Stabbypossum_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Item : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Item);
      begin
         if Name not in
           "schema" | "owner" | "operation" | "timeline" | "entry_key" |
           "mutation_key" | "entry_id" | "object_id" | "revision" |
           "projection_kind" | "projection" | "counter"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      if Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.Object_Value
        or else Field_Count (Value) /=
          (if Stabbypossum_JSON.Has_Field (Value, "counter") then 12 else 11)
      then
         return False;
      end if;
      Stabbypossum_JSON.Iterate (Value, Check_Field'Access);
      return Valid;
   end Mutation_Field_Set_Valid;

   function Metadata_From_Record
     (State_Record : Stabbypossum_JSON.Value; Metadata : out Entry_Metadata) return Boolean
   is
      Mutation : Stabbypossum_JSON.Value;
      Operation_Name : Unbounded_String;
   begin
      Metadata := Null_Metadata;
      if not State_Field_Set_Valid (State_Record)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Record, "schema")) /=
          Stabbypossum_JSON.Integer_Value
        or else Require_Natural_Field (State_Record, "schema") /= State_Schema
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Record, "accounting_generation")) /=
          Stabbypossum_JSON.Integer_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Record, "journal_count_after")) /=
          Stabbypossum_JSON.Integer_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Record, "live_count_after")) /=
          Stabbypossum_JSON.Integer_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Record, "high_water_after")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Record, "mutation")) /=
          Stabbypossum_JSON.Object_Value
      then
         return False;
      end if;
      Mutation := Stabbypossum_JSON.Field (State_Record, "mutation");
      if not Mutation_Field_Set_Valid (Mutation)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "schema")) /=
          Stabbypossum_JSON.Integer_Value
        or else Require_Natural_Field (Mutation, "schema") /=
          Stabbypossum_Local_Delivery_Helpers.Schema_Version
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "owner"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "timeline")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "entry_id")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "object_id")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "entry_key")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "mutation_key")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "revision")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "operation")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "projection_kind")) /=
          Stabbypossum_JSON.String_Value
        or else Require_String_Field (Mutation, "projection_kind") not in
          "status" | "notification"
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Mutation, "projection")) /=
          Stabbypossum_JSON.Object_Value
      then
         return False;
      end if;
      Operation_Name := To_Unbounded_String
        (Require_String_Field (Mutation, "operation"));
      if To_String (Operation_Name) = "upsert" then
         Metadata.Operation :=
           Stabbypossum_Local_Delivery_Helpers.Upsert_Operation;
      elsif To_String (Operation_Name) = "delete" then
         Metadata.Operation :=
           Stabbypossum_Local_Delivery_Helpers.Delete_Operation;
      else
         return False;
      end if;
      Metadata.Entry_ID := To_Unbounded_String
        (Require_String_Field (Mutation, "entry_id"));
      Metadata.Object_ID := To_Unbounded_String
        (Require_String_Field (Mutation, "object_id"));
      Metadata.Entry_Key := To_Unbounded_String
        (Require_String_Field (Mutation, "entry_key"));
      Metadata.Mutation_Key := To_Unbounded_String
        (Require_String_Field (Mutation, "mutation_key"));
      Metadata.Revision := To_Unbounded_String
        (Require_String_Field (Mutation, "revision"));
      Metadata.Accounting_Generation :=
        Require_Natural_Field (State_Record, "accounting_generation");
      Metadata.Journal_Count_After :=
        Require_Natural_Field (State_Record, "journal_count_after");
      Metadata.Live_Count_After := Require_Natural_Field (State_Record, "live_count_after");
      Metadata.High_Water_After := To_Unbounded_String
        (Require_String_Field (State_Record, "high_water_after"));
      Metadata.Valid :=
        Length (Metadata.Entry_ID) in
          1 .. Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
        and then Length (Metadata.Object_ID) in
          1 .. Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
        and then Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
          (To_String (Metadata.Entry_Key))
        and then Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
          (To_String (Metadata.Mutation_Key))
        and then
          (if Metadata.Operation =
             Stabbypossum_Local_Delivery_Helpers.Upsert_Operation
           then Stabbypossum_Local_Delivery_Helpers.Valid_Revision
             (To_String (Metadata.Revision))
           else Length (Metadata.Revision) = 0)
        and then
          (Length (Metadata.High_Water_After) = 0
           or else Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
             (To_String (Metadata.High_Water_After)));
      return Metadata.Valid;
   exception
      when others =>
         Metadata := Null_Metadata;
         return False;
   end Metadata_From_Record;

   procedure Read_JSON
     (Target  : State_Target;
      Path    : String;
      Maximum : Positive;
      Value   : out Stabbypossum_JSON.Value;
      Status  : out Read_Status)
   is
      Text : Unbounded_String;
      Result : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Value := Stabbypossum_JSON.Create_Null;
      Stabbypossum_FS.Read_Exact_File_Under
        (To_String (Target.Storage_Root), Path, Maximum, Text, Result);
      case Result is
         when Stabbypossum_FS.Read_Succeeded =>
            Value := Read (To_String (Text));
            Status := State_Found;
         when Stabbypossum_FS.Read_Not_Found =>
            Status := State_Missing;
         when Stabbypossum_FS.Read_Too_Large =>
            Status := State_Invalid;
         when others =>
            Status := State_IO_Error;
      end case;
   exception
      when Stabbypossum_JSON.Invalid_JSON =>
         Value := Stabbypossum_JSON.Create_Null;
         Status := State_Invalid;
      when others =>
         Value := Stabbypossum_JSON.Create_Null;
         Status := State_IO_Error;
   end Read_JSON;

   procedure Read_Record
     (Target   : State_Target;
      Entry_ID : String;
      State_Record : out Stabbypossum_JSON.Value;
      Metadata : out Entry_Metadata;
      Status   : out Read_Status)
   is
   begin
      State_Record := Stabbypossum_JSON.Create_Null;
      Metadata := Null_Metadata;
      if not Target.Valid then
         Status := State_Invalid_Target;
         return;
      elsif Entry_ID'Length not in
        1 .. Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
      then
         Status := State_Invalid;
         return;
      end if;
      Read_JSON
        (Target, Entry_Path (Target, Entry_ID), Max_State_Record_Bytes,
         State_Record, Status);
      if Status = State_Found then
         if not Metadata_From_Record (State_Record, Metadata)
           or else To_String (Metadata.Entry_ID) /= Entry_ID
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (State_Record,
             "mutation"),
             "schema")) /=
             Stabbypossum_JSON.Integer_Value
           or else Require_Natural_Field
             (Stabbypossum_JSON.Field (State_Record, "mutation"), "schema") /=
               Stabbypossum_Local_Delivery_Helpers.Schema_Version
           or else Require_String_Field (Stabbypossum_JSON.Field (State_Record, "mutation"), "timeline") /=
             Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Target.Timeline)
           or else Require_String_Field (Stabbypossum_JSON.Field (State_Record, "mutation"), "owner") /=
             To_String (Target.Owner)
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (State_Record,
             "mutation"),
             "projection_kind"))
             /= Stabbypossum_JSON.String_Value
           or else Require_String_Field
             (Stabbypossum_JSON.Field (State_Record, "mutation"), "projection_kind") not in
               "status" | "notification"
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (State_Record,
             "mutation"),
             "projection")) /=
             Stabbypossum_JSON.Object_Value
         then
            State_Record := Stabbypossum_JSON.Create_Null;
            Metadata := Null_Metadata;
            Status := State_Invalid;
         end if;
      end if;
   end Read_Record;

   procedure Lookup
     (Target    : State_Target;
      Entry_ID  : String;
      Object_ID : String;
      Metadata  : out Entry_Metadata;
      Status    : out Read_Status)
   is
      Resolved_Entry : Unbounded_String := To_Unbounded_String (Entry_ID);
      Alias : Stabbypossum_JSON.Value;
      State_Document : Stabbypossum_JSON.Value;
   begin
      Metadata := Null_Metadata;
      if not Target.Valid then
         Status := State_Invalid_Target;
         return;
      elsif Entry_ID = "" and then Object_ID = "" then
         Status := State_Invalid;
         return;
      end if;
      if Length (Resolved_Entry) = 0 then
         Read_JSON
           (Target, Object_Path (Target, Object_ID), Max_Small_Record_Bytes,
            Alias, Status);
         if Status /= State_Found then
            return;
         elsif Field_Count (Alias) /= 4
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Alias, "schema")) /=
             Stabbypossum_JSON.Integer_Value
           or else Require_Natural_Field (Alias, "schema") /= State_Schema
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Alias, "object_id")) /=
             Stabbypossum_JSON.String_Value
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Alias, "entry_id")) /=
             Stabbypossum_JSON.String_Value
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Alias, "ambiguous")) /=
             Stabbypossum_JSON.Boolean_Value
           or else Require_String_Field (Alias, "object_id") /= Object_ID
         then
            Status := State_Invalid;
            return;
         elsif Stabbypossum_JSON.As_Boolean (Stabbypossum_JSON.Field (Alias, "ambiguous")) then
            Status := State_Invalid;
            return;
         end if;
         Resolved_Entry := To_Unbounded_String
           (Require_String_Field (Alias, "entry_id"));
      end if;
      Read_Record
        (Target, To_String (Resolved_Entry), State_Document, Metadata, Status);
      if Status = State_Found
        and then Object_ID /= ""
        and then To_String (Metadata.Object_ID) /= Object_ID
      then
         Metadata := Null_Metadata;
         Status := State_Invalid;
      end if;
   exception
      when others =>
         Metadata := Null_Metadata;
         Status := State_IO_Error;
   end Lookup;

   procedure Lookup_Key
     (Target    : State_Target;
      Entry_Key : String;
      Metadata  : out Entry_Metadata;
      Status    : out Read_Status)
   is
      Alias : Stabbypossum_JSON.Value;
      State_Document : Stabbypossum_JSON.Value;
   begin
      Metadata := Null_Metadata;
      if not Target.Valid then
         Status := State_Invalid_Target;
         return;
      elsif not Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key (Entry_Key) then
         Status := State_Invalid;
         return;
      end if;
      Read_JSON
        (Target, Key_Path (Target, Entry_Key), Max_Small_Record_Bytes,
         Alias, Status);
      if Status /= State_Found then
         return;
      elsif Field_Count (Alias) /= 3
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Alias, "schema"))
          /= Stabbypossum_JSON.Integer_Value
        or else Require_Natural_Field (Alias, "schema") /= State_Schema
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Alias, "entry_key"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Alias, "entry_id"))
          /= Stabbypossum_JSON.String_Value
        or else Require_String_Field (Alias, "entry_key") /= Entry_Key
      then
         Status := State_Invalid;
         return;
      end if;
      Read_Record
        (Target, Require_String_Field (Alias, "entry_id"), State_Document, Metadata, Status);
      if Status = State_Found
        and then To_String (Metadata.Entry_Key) /= Entry_Key
      then
         Metadata := Null_Metadata;
         Status := State_Invalid;
      end if;
   exception
      when others =>
         Metadata := Null_Metadata;
         Status := State_IO_Error;
   end Lookup_Key;

   function Ensure_Directories (Target : State_Target) return Boolean is
   begin
      return Stabbypossum_FS.Durable_Create_Storage_Path_Under
        (To_String (Target.Storage_Root), Version_Root (Target))
        and then Stabbypossum_FS.Durable_Create_Storage_Path_Under
        (To_String (Target.Storage_Root), State_Root (Target))
        and then Stabbypossum_FS.Durable_Create_Storage_Path_Under
          (To_String (Target.Storage_Root), Entries_Root (Target))
        and then Stabbypossum_FS.Durable_Create_Storage_Path_Under
          (To_String (Target.Storage_Root), Objects_Root (Target))
        and then Stabbypossum_FS.Durable_Create_Storage_Path_Under
          (To_String (Target.Storage_Root), Keys_Root (Target));
   end Ensure_Directories;

   procedure Publish_Alias
     (Target   : State_Target;
      Path     : String;
      Expected : Stabbypossum_JSON.Value;
      Status   : out Write_Status)
   is
      Mutation : Stabbypossum_FS.Mutation_Status;
      Existing : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;
      Encoded : constant String := Write (Expected);
   begin
      Stabbypossum_FS.Write_Durable_New_Storage_File_Under
        (To_String (Target.Storage_Root), Path, Encoded, Mutation);
      if Mutation = Stabbypossum_FS.Mutation_Succeeded then
         Status := State_Written;
      elsif Mutation in Stabbypossum_FS.Target_Exists | Stabbypossum_FS.Ambiguous_Result then
         Read_JSON (Target, Path, Max_Small_Record_Bytes, Existing, Read_Result);
         if Read_Result = State_Found
           and then Write (Existing) = Encoded
         then
            Status := State_Already_Current;
         elsif Read_Result = State_Found then
            --  Same path, different content: a real divergence, unlike the
            --  benign replay a no-replace create reports as EEXIST.
            Stabbypossum_Log.Error_XULF
              (Context => "local-delivery.state",
               Event   => "alias-conflict",
               Reason  => "existing-alias-content-differs",
               File    => "src/storage/stabbypossum_local_delivery_state.adb",
               Line    => 1,
               Site    => "xulf-5d1e8a47-9c3b-4f26-b8e0-7a2c6d4f9e13",
               Extra   =>
                 Stabbypossum_Log.Field
                   ("timeline",
                    Stabbypossum_Local_Delivery_Helpers.Timeline_Name
                      (Target.Timeline))
                 & Stabbypossum_Log.Field
                   ("owner", (if To_String (Target.Owner) = ""
                              then "n/a" else To_String (Target.Owner)))
                 & Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "timeline,owner,path,retry");
            Status := State_Write_Conflict;
         else
            Status := State_Write_IO_Error;
         end if;
      else
         Status := State_Write_IO_Error;
      end if;
   end Publish_Alias;

   procedure Write_Record
     (Target   : State_Target;
      State_Record : Stabbypossum_JSON.Value;
      Metadata : Entry_Metadata;
      Status   : out Write_Status)
   is
      Parsed : Entry_Metadata;
      Key_Alias : Stabbypossum_JSON.Value := Create_Object;
      Object_Alias : Stabbypossum_JSON.Value := Create_Object;
      Alias_Status : Write_Status;
      Existing_Object : Stabbypossum_JSON.Value;
      Existing_State : Stabbypossum_JSON.Value;
      Existing_Metadata : Entry_Metadata;
      Read_Result : Read_Status;
      Encoded : Unbounded_String;
   begin
      if not Target.Valid then
         Status := State_Write_Invalid_Target;
         return;
      elsif not Metadata.Valid
        or else not Metadata_From_Record (State_Record, Parsed)
        or else Parsed.Entry_ID /= Metadata.Entry_ID
        or else Parsed.Object_ID /= Metadata.Object_ID
        or else Parsed.Entry_Key /= Metadata.Entry_Key
        or else Parsed.Mutation_Key /= Metadata.Mutation_Key
        or else Parsed.Revision /= Metadata.Revision
        or else Parsed.Operation /= Metadata.Operation
        or else Parsed.Accounting_Generation /= Metadata.Accounting_Generation
        or else Parsed.Journal_Count_After /= Metadata.Journal_Count_After
        or else Parsed.Live_Count_After /= Metadata.Live_Count_After
        or else Parsed.High_Water_After /= Metadata.High_Water_After
      then
         Status := State_Write_Invalid;
         return;
      elsif not Ensure_Directories (Target) then
         Status := State_Write_IO_Error;
         return;
      end if;

      Read_JSON
        (Target, Entry_Path (Target, To_String (Metadata.Entry_ID)),
         Max_State_Record_Bytes, Existing_State, Read_Result);
      if Read_Result = State_Found then
         if not Metadata_From_Record (Existing_State, Existing_Metadata)
           or else Existing_Metadata.Entry_ID /= Metadata.Entry_ID
           or else Existing_Metadata.Object_ID /= Metadata.Object_ID
           or else Existing_Metadata.Entry_Key /= Metadata.Entry_Key
         then
            Status := State_Write_Conflict;
            return;
         elsif String'(Write (Existing_State)) =
           String'(Write (State_Record))
         then
            Status := State_Already_Current;
            return;
         elsif not Stabbypossum_Local_Delivery_Helpers.Order_Key_Is_Later
           (To_String (Metadata.Mutation_Key),
            To_String (Existing_Metadata.Mutation_Key))
         then
            Status := State_Write_Conflict;
            return;
         end if;
      elsif Read_Result /= State_Missing then
         Status :=
           (if Read_Result = State_Invalid
            then State_Write_Conflict else State_Write_IO_Error);
         return;
      end if;

      Stabbypossum_JSON.Set_Field (Key_Alias, "schema", State_Schema);
      Stabbypossum_JSON.Set_Field (Key_Alias, "entry_key", To_String (Metadata.Entry_Key));
      Stabbypossum_JSON.Set_Field (Key_Alias, "entry_id", To_String (Metadata.Entry_ID));
      Publish_Alias
        (Target, Key_Path (Target, To_String (Metadata.Entry_Key)),
         Key_Alias, Alias_Status);
      if Alias_Status not in State_Written | State_Already_Current then
         Status := Alias_Status;
         return;
      end if;

      Stabbypossum_JSON.Set_Field (Object_Alias, "schema", State_Schema);
      Stabbypossum_JSON.Set_Field (Object_Alias, "object_id", To_String (Metadata.Object_ID));
      Stabbypossum_JSON.Set_Field (Object_Alias, "entry_id", To_String (Metadata.Entry_ID));
      Stabbypossum_JSON.Set_Field (Object_Alias, "ambiguous", False);
      Publish_Alias
        (Target, Object_Path (Target, To_String (Metadata.Object_ID)),
         Object_Alias, Alias_Status);
      if Alias_Status = State_Write_Conflict then
         Read_JSON
           (Target, Object_Path (Target, To_String (Metadata.Object_ID)),
            Max_Small_Record_Bytes, Existing_Object, Read_Result);
         if Read_Result /= State_Found
           or else Field_Count (Existing_Object) /= 4
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Existing_Object, "schema")) /=
             Stabbypossum_JSON.Integer_Value
           or else Require_Natural_Field (Existing_Object, "schema") /= State_Schema
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Existing_Object, "object_id")) /=
             Stabbypossum_JSON.String_Value
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Existing_Object, "entry_id")) /=
             Stabbypossum_JSON.String_Value
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Existing_Object, "ambiguous")) /=
             Stabbypossum_JSON.Boolean_Value
           or else Require_String_Field (Existing_Object, "object_id") /=
             To_String (Metadata.Object_ID)
         then
            Status := State_Write_Conflict;
            return;
         end if;
         Stabbypossum_JSON.Set_Field (Existing_Object, "ambiguous", True);
         if not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
           (To_String (Target.Storage_Root),
            Object_Path (Target, To_String (Metadata.Object_ID)),
            Write (Existing_Object))
         then
            Status := State_Write_IO_Error;
            return;
         end if;
      elsif Alias_Status not in State_Written | State_Already_Current then
         Status := Alias_Status;
         return;
      end if;

      Encoded := To_Unbounded_String (Write (State_Record));
      if Length (Encoded) > Max_State_Record_Bytes
        or else not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (To_String (Target.Storage_Root),
           Entry_Path (Target, To_String (Metadata.Entry_ID)),
           To_String (Encoded))
      then
         Status := State_Write_IO_Error;
         return;
      end if;
      Status := State_Written;
   exception
      when others =>
         Status := State_Write_IO_Error;
   end Write_Record;

   procedure Rollback_Aliases
     (Target   : State_Target;
      Metadata : Entry_Metadata;
      Removed  : out Natural;
      Status   : out Write_Status)
   is
      Value : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;

      procedure Drop_Alias (Path : String) is
      begin
         Read_JSON (Target, Path, Max_Small_Record_Bytes, Value, Read_Result);
         case Read_Result is
            when State_Missing =>
               return;
            when State_IO_Error | State_Invalid_Target =>
               Status := State_Write_IO_Error;
               return;
            when State_Invalid =>
               --  Unparseable alias: only the interrupted write can have
               --  produced it.
               null;
            when State_Found =>
               if Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "entry_id"))
                    /= Stabbypossum_JSON.String_Value
                 or else Require_String_Field (Value, "entry_id")
                    /= To_String (Metadata.Entry_ID)
                 or else
                   (Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "ambiguous"))
                      = Stabbypossum_JSON.Boolean_Value
                    and then Stabbypossum_JSON.Boolean_Field (Value, "ambiguous"))
               then
                  return;
               end if;
         end case;
         if Stabbypossum_FS.Durable_Delete_Storage_File_Under
           (To_String (Target.Storage_Root), Path)
         then
            Removed := Removed + 1;
         else
            Status := State_Write_IO_Error;
         end if;
      end Drop_Alias;
   begin
      Removed := 0;
      Status := State_Written;
      if not Target.Valid or else not Metadata.Valid then
         Status := State_Write_Invalid_Target;
         return;
      end if;
      Read_JSON
        (Target, Entry_Path (Target, To_String (Metadata.Entry_ID)),
         Max_State_Record_Bytes, Value, Read_Result);
      if Read_Result /= State_Missing then
         --  A point record exists, so the aliases are live and must stay.
         return;
      end if;
      Drop_Alias (Key_Path (Target, To_String (Metadata.Entry_Key)));
      Drop_Alias (Object_Path (Target, To_String (Metadata.Object_ID)));
   exception
      when others =>
         Status := State_Write_IO_Error;
   end Rollback_Aliases;

   procedure Read_Target_Metadata
     (Target : State_Target;
      Value  : out Target_Metadata;
      Status : out Read_Status)
   is
      State_Document : Stabbypossum_JSON.Value;
   begin
      Value := (others => <>);
      if not Target.Valid then
         Status := State_Invalid_Target;
         return;
      end if;
      Read_JSON
        (Target, Meta_Path (Target), Max_Small_Record_Bytes,
         State_Document, Status);
      if Status /= State_Found then
         return;
      elsif Field_Count (State_Document) /= 5
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Document, "schema")) /=
          Stabbypossum_JSON.Integer_Value
        or else Require_Natural_Field (State_Document, "schema") /= State_Schema
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Document, "generation")) /=
          Stabbypossum_JSON.Integer_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Document, "journal_count")) /=
          Stabbypossum_JSON.Integer_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Document, "live_count")) /=
          Stabbypossum_JSON.Integer_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Document, "high_water")) /=
          Stabbypossum_JSON.String_Value
      then
         Status := State_Invalid;
         return;
      end if;
      Value.Generation := Require_Natural_Field (State_Document, "generation");
      Value.Journal_Count := Require_Natural_Field (State_Document, "journal_count");
      Value.Live_Count := Require_Natural_Field (State_Document, "live_count");
      Value.High_Water := To_Unbounded_String
        (Require_String_Field (State_Document, "high_water"));
      Value.Valid := Length (Value.High_Water) = 0
        or else Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
          (To_String (Value.High_Water));
      if not Value.Valid then
         Status := State_Invalid;
      end if;
   exception
      when others =>
         Value := (others => <>);
         Status := State_IO_Error;
   end Read_Target_Metadata;

   procedure Write_Target_Metadata
     (Target : State_Target;
      Value  : Target_Metadata;
      Status : out Write_Status)
   is
      State_Document : Stabbypossum_JSON.Value := Create_Object;
   begin
      if not Target.Valid then
         Status := State_Write_Invalid_Target;
         return;
      elsif not Value.Valid
        or else
          (Length (Value.High_Water) > 0
           and then not Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
             (To_String (Value.High_Water)))
      then
         Status := State_Write_Invalid;
         return;
      elsif not Ensure_Directories (Target) then
         Status := State_Write_IO_Error;
         return;
      end if;
      Stabbypossum_JSON.Set_Field (State_Document, "schema", State_Schema);
      Stabbypossum_JSON.Set_Field (State_Document, "generation", Value.Generation);
      Stabbypossum_JSON.Set_Field (State_Document, "journal_count", Value.Journal_Count);
      Stabbypossum_JSON.Set_Field (State_Document, "live_count", Value.Live_Count);
      Stabbypossum_JSON.Set_Field (State_Document, "high_water", To_String (Value.High_Water));
      Status :=
        (if Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
           (To_String (Target.Storage_Root), Meta_Path (Target),
            Write (State_Document))
         then State_Written else State_Write_IO_Error);
   end Write_Target_Metadata;

   procedure Scan_Entries
     (Target  : State_Target;
      Process : not null access procedure
        (Metadata : Entry_Metadata; Created_At : String);
      Status  : out Read_Status)
   is
      Root : constant String := Entries_Root (Target);
      Unread : Boolean := False;

      procedure Inspect_File (Path : String) is
         State_Document : Stabbypossum_JSON.Value;
         Metadata : Entry_Metadata;
         Read_Result : Read_Status;
      begin
         Read_JSON
           (Target, Path, Max_State_Record_Bytes, State_Document, Read_Result);
         if Read_Result /= State_Found
           or else not Metadata_From_Record (State_Document, Metadata)
         then
            Unread := True;
            return;
         end if;
         Process
           (Metadata,
            Stabbypossum_JSON.String_Field
              (Stabbypossum_JSON.Object_Field
                 (Stabbypossum_JSON.Object_Field (State_Document, "mutation"),
                  "projection"),
               "created_at"));
      exception
         when others =>
            Unread := True;
      end Inspect_File;
   begin
      if not Target.Valid then
         Status := State_Invalid_Target;
         return;
      end if;
      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), Root)
      is
         when Stabbypossum_FS.Probe_Missing =>
            Status := State_Found;
            return;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Status := State_IO_Error;
            return;
         when Stabbypossum_FS.Probe_Present =>
            null;
      end case;
      if not Stabbypossum_FS.Scan_Immediate_Files_Under
        (Root, Inspect_File'Access)
        or else Unread
      then
         Status := State_IO_Error;
      else
         Status := State_Found;
      end if;
   exception
      when others =>
         Status := State_IO_Error;
   end Scan_Entries;

   procedure Rebuild_Target_Metadata
     (Target       : State_Target;
      Record_Count : out Natural;
      Value        : out Target_Metadata;
      Status       : out Read_Status)
   is
      Invalid : Boolean := False;
      IO_Error : Boolean := False;
      Root : constant String := Entries_Root (Target);

      procedure Inspect_File (Path : String) is
         State_Document : Stabbypossum_JSON.Value;
         Metadata : Entry_Metadata;
         Read_Result : Read_Status;
         Name : constant String := Ada.Directories.Simple_Name (Path);
      begin
         Read_JSON
           (Target, Path, Max_State_Record_Bytes, State_Document, Read_Result);
         if Read_Result /= State_Found then
            if Read_Result = State_IO_Error or else Read_Result = State_Missing then
               IO_Error := True;
            else
               Invalid := True;
            end if;
            return;
         elsif not Metadata_From_Record (State_Document, Metadata)
           or else Require_String_Field (Stabbypossum_JSON.Field (State_Document, "mutation"), "timeline") /=
             Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Target.Timeline)
           or else Require_String_Field (Stabbypossum_JSON.Field (State_Document, "mutation"), "owner") /=
             To_String (Target.Owner)
           or else Name /=
             "entry-" & Digest (To_String (Metadata.Entry_ID)) & ".json"
         then
            Invalid := True;
            return;
         elsif Record_Count = Natural'Last then
            Invalid := True;
            return;
         end if;
         Record_Count := Record_Count + 1;
         if Metadata.Operation =
           Stabbypossum_Local_Delivery_Helpers.Upsert_Operation
         then
            if Value.Live_Count = Natural'Last then
               Invalid := True;
               return;
            end if;
            Value.Live_Count := Value.Live_Count + 1;
         end if;
         if Length (Value.High_Water) = 0
           or else Stabbypossum_Local_Delivery_Helpers.Order_Key_Is_Later
             (To_String (Metadata.Entry_Key), To_String (Value.High_Water))
         then
            Value.High_Water := Metadata.Entry_Key;
         end if;
      exception
         when others =>
            IO_Error := True;
      end Inspect_File;

      procedure Inspect_Directory (Path : String) is
         pragma Unreferenced (Path);
      begin
         Invalid := True;
      end Inspect_Directory;
   begin
      Record_Count := 0;
      Value :=
        (Generation => 0,
         Journal_Count => 0,
         Live_Count => 0,
         High_Water => Null_Unbounded_String,
         Valid      => False);
      if not Target.Valid then
         Status := State_Invalid_Target;
         return;
      end if;
      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), Root)
      is
         when Stabbypossum_FS.Probe_Missing =>
            Value.Valid := True;
            Status := State_Found;
            return;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Status := State_IO_Error;
            return;
         when Stabbypossum_FS.Probe_Present =>
            null;
      end case;
      if not Stabbypossum_FS.Scan_Immediate_Files_Under
        (Root, Inspect_File'Access)
        or else not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
          (Root, Inspect_Directory'Access)
      then
         Status := State_IO_Error;
      elsif IO_Error then
         Status := State_IO_Error;
      elsif Invalid then
         Status := State_Invalid;
      else
         Value.Valid := True;
         Status := State_Found;
      end if;
   exception
      when others =>
         Record_Count := 0;
         Value := (others => <>);
         Status := State_IO_Error;
   end Rebuild_Target_Metadata;

   procedure Read_Pending
     (Target : State_Target;
      Value  : out Stabbypossum_JSON.Value;
      Status : out Read_Status)
   is
   begin
      if not Target.Valid then
         Value := Stabbypossum_JSON.Create_Null;
         Status := State_Invalid_Target;
      else
         Read_JSON
           (Target, Pending_Path (Target), Max_State_Record_Bytes,
            Value, Status);
      end if;
   end Read_Pending;

   procedure Write_Pending
     (Target : State_Target;
      Value  : Stabbypossum_JSON.Value;
      Status : out Write_Status)
   is
      Encoded : Unbounded_String;
   begin
      if not Target.Valid then
         Status := State_Write_Invalid_Target;
      elsif Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.Object_Value then
         Status := State_Write_Invalid;
      elsif not Ensure_Directories (Target) then
         Status := State_Write_IO_Error;
      else
         Encoded := To_Unbounded_String (Write (Value));
         if Length (Encoded) > Max_State_Record_Bytes then
            Status := State_Write_Invalid;
         else
            Status :=
              (if Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                 (To_String (Target.Storage_Root), Pending_Path (Target),
                  To_String (Encoded))
               then State_Written else State_Write_IO_Error);
         end if;
      end if;
   exception
      when others =>
         Status := State_Write_IO_Error;
   end Write_Pending;

   procedure Clear_Pending
     (Target : State_Target;
      Status : out Write_Status)
   is
   begin
      if not Target.Valid then
         Status := State_Write_Invalid_Target;
      elsif Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), Pending_Path (Target)) =
          Stabbypossum_FS.Probe_Missing
      then
         Status := State_Already_Current;
      elsif Stabbypossum_FS.Durable_Delete_Storage_File_Under
        (To_String (Target.Storage_Root), Pending_Path (Target))
      then
         Status := State_Written;
      else
         Status := State_Write_IO_Error;
      end if;
   end Clear_Pending;

   procedure Activation
     (Target : State_Target;
      Status : out Activation_Status)
   is
      Value : Stabbypossum_JSON.Value;
      Read_Result : Read_Status;
   begin
      if not Target.Valid then
         Status := State_Activation_Invalid;
         return;
      end if;
      Read_JSON (Target, Active_Path (Target), Max_Small_Record_Bytes,
                 Value, Read_Result);
      case Read_Result is
         when State_Missing => Status := State_Not_Active;
         when State_IO_Error => Status := State_Activation_IO_Error;
         when State_Invalid | State_Invalid_Target =>
            Status := State_Activation_Invalid;
         when State_Found =>
            if Field_Count (Value) = 3
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "schema")) =
                Stabbypossum_JSON.Integer_Value
              and then Require_Natural_Field (Value, "schema") = State_Schema
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "timeline")) =
                Stabbypossum_JSON.String_Value
              and then Require_String_Field (Value, "timeline") =
                Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Target.Timeline)
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "owner")) =
                Stabbypossum_JSON.String_Value
              and then Require_String_Field (Value, "owner") = To_String (Target.Owner)
            then
               Status := State_Active;
            else
               Status := State_Activation_Invalid;
            end if;
      end case;
   exception
      when others =>
         Status := State_Activation_IO_Error;
   end Activation;

   procedure Activate
     (Target : State_Target;
      Status : out Write_Status)
   is
      Value : Stabbypossum_JSON.Value := Create_Object;
      Mutation : Stabbypossum_FS.Mutation_Status;
      Current : Activation_Status;
   begin
      if not Target.Valid then
         Status := State_Write_Invalid_Target;
         return;
      elsif not Ensure_Directories (Target) then
         Status := State_Write_IO_Error;
         return;
      end if;
      Stabbypossum_JSON.Set_Field (Value, "schema", State_Schema);
      Stabbypossum_JSON.Set_Field (Value, "timeline",
         Stabbypossum_Local_Delivery_Helpers.Timeline_Name (Target.Timeline));
      Stabbypossum_JSON.Set_Field (Value, "owner", To_String (Target.Owner));
      Stabbypossum_FS.Write_Durable_New_Storage_File_Under
        (To_String (Target.Storage_Root), Active_Path (Target),
         Write (Value), Mutation);
      if Mutation = Stabbypossum_FS.Mutation_Succeeded then
         Status := State_Written;
      elsif Mutation in Stabbypossum_FS.Target_Exists | Stabbypossum_FS.Ambiguous_Result then
         Activation (Target, Current);
         Status :=
           (if Current = State_Active
            then State_Already_Current else State_Write_Conflict);
      else
         Status := State_Write_IO_Error;
      end if;
   end Activate;

end Stabbypossum_Local_Delivery_State;
