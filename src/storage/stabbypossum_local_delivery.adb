with Stabbypossum_Legacy_Fields;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_Base64;
with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_FS;
with Stabbypossum_JSON_Lexical_Boundary;
with Stabbypossum_Local_Delivery_State;
with Stabbypossum_Local_Delivery_State_Helpers;
with Stabbypossum_Log;

package body Stabbypossum_Local_Delivery is
   use type Ada.Containers.Count_Type;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_FS.Bounded_Read_Status;
   use type Stabbypossum_FS.Mutation_Status;
   use type Stabbypossum_FS.Path_Probe_Status;
   use type Stabbypossum_JSON_Lexical_Boundary.Scan_Status;
   use type Stabbypossum_Local_Delivery_Helpers.Identity_Binding_Decision;
   use type Stabbypossum_Local_Delivery_Helpers.Journal_File_Kind;
   use type Stabbypossum_Local_Delivery_Helpers.Mutation_Decision;
   use type Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;
   use type Stabbypossum_Local_Delivery_Helpers.Counter_Delta_Kind;
   use type Stabbypossum_Local_Delivery_Helpers.Merge_Action;
   use type Stabbypossum_Local_Delivery_Helpers.Projection_Kind;
   use type Stabbypossum_Local_Delivery_Helpers.Timeline_Kind;
   use type Stabbypossum_Local_Delivery_State.Activation_Status;
   use type Stabbypossum_Local_Delivery_State.Read_Status;
   use type Stabbypossum_Local_Delivery_State.Write_Status;
   use type Stabbypossum_Local_Delivery_State_Helpers.Accounting_Decision;

   Schema : constant Positive :=
     Stabbypossum_Local_Delivery_Helpers.Schema_Version;
   Maximum_Page_Hops : constant Positive := 100_000;
   Gate_Count : constant Positive := 32;
   Max_Cursor_Wire_Bytes : constant Positive := 2_048;
   Cursor_Domain : constant String := "instance-timeline-cursor-v1";

   type Pending_Settlement is
     (Pending_None,
      Pending_Completed,
      Pending_Rolled_Back,
      Pending_Corrupt,
      Pending_IO_Error);

   procedure Settle_Pending
     (Target  : Delivery_Target;
      Outcome : out Pending_Settlement);

   protected type Mutation_Gate is
      entry Lock;
      procedure Unlock;
   private
      Busy : Boolean := False;
   end Mutation_Gate;

   protected body Mutation_Gate is
      entry Lock when not Busy is
      begin
         Busy := True;
      end Lock;

      procedure Unlock is
      begin
         Busy := False;
      end Unlock;
   end Mutation_Gate;

   subtype Gate_Index is Natural range 0 .. Gate_Count - 1;
   type Gate_Array is array (Gate_Index) of Mutation_Gate;
   Timeline_Gates : Gate_Array;

   package Text_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive,
      Element_Type => String);

   type Load_Status is (Load_OK, Load_Missing, Load_Invalid, Load_IO_Error);
   type Reservation_Load_Status is
     (Reservation_Loaded,
      Reservation_Missing,
      Reservation_Invalid,
      Reservation_IO_Error);
   type Journal_Publish_Status is
     (Journal_Published, Journal_Present, Journal_Publish_Not_Recovered,
      Journal_Publish_Stale, Journal_Publish_Conflict,
      Journal_Publish_IO_Error);

   function Timeline_Name (Timeline : Timeline_Kind) return String renames
     Stabbypossum_Local_Delivery_Helpers.Timeline_Name;

   function Projection_Name (Projection : Projection_Kind) return String
     renames Stabbypossum_Local_Delivery_Helpers.Projection_Name;


   function Null_Mutation return Timeline_Mutation is
     ((Target_Timeline => Federated_Timeline,
       Target_Owner    => Null_Unbounded_String,
       Operation       => Upsert_Operation,
       Entry_Key       => Null_Unbounded_String,
       Mutation_Key    => Null_Unbounded_String,
       Entry_ID        => Null_Unbounded_String,
       Object_ID       => Null_Unbounded_String,
       Revision        => Null_Unbounded_String,
       Projection_Type => Status_Projection,
       Projection      => Stabbypossum_JSON.Create_Null,
       Counter_Kind    => No_Counter,
       Counter_Value   => Null_Unbounded_String,
       Valid           => False));

   function Null_Cursor return Timeline_Cursor is
     ((Target_Timeline => Federated_Timeline,
       Target_Owner    => Null_Unbounded_String,
       Before_Key      => Null_Unbounded_String,
       Page_Hint       => Null_Unbounded_String,
       Valid           => False));

   function Null_Journal_Cursor return Journal_Cursor is
     ((Target_Timeline => Federated_Timeline,
       Target_Owner    => Null_Unbounded_String,
       After_Record    => Null_Unbounded_String,
       Valid           => False));

   function Sign_Cursor
     (Secret, Payload : String;
      Domain          : String := Cursor_Domain) return String
   is
      Context : GNAT.SHA256.Context :=
        GNAT.SHA256.HMAC_Initial_Context (Key => Secret);
   begin
      GNAT.SHA256.Update (Context, Domain & ASCII.NUL & Payload);
      return GNAT.SHA256.Digest (Context);
   end Sign_Cursor;

   function Base64URL_Encode (Value : String) return String is
      Encoded : String := Stabbypossum_Base64.Encode (Value);
      Last    : Natural := Encoded'Last;
   begin
      for Index in Encoded'Range loop
         if Encoded (Index) = '+' then
            Encoded (Index) := '-';
         elsif Encoded (Index) = '/' then
            Encoded (Index) := '_';
         end if;
      end loop;
      while Last >= Encoded'First and then Encoded (Last) = '=' loop
         Last := Last - 1;
      end loop;
      return (if Last < Encoded'First then "" else Encoded (Encoded'First .. Last));
   end Base64URL_Encode;

   function Base64URL_Decode (Value : String; Success : out Boolean)
      return String
   is
      Padding : constant Natural := (4 - Value'Length mod 4) mod 4;
      Encoded : String (1 .. Value'Length + Padding);
   begin
      Success := False;
      if Value = "" or else Value'Length > Max_Cursor_Wire_Bytes then
         return "";
      end if;
      for Offset in 0 .. Value'Length - 1 loop
         declare
            Ch : constant Character := Value (Value'First + Offset);
         begin
            if Ch = '-' then
               Encoded (Offset + 1) := '+';
            elsif Ch = '_' then
               Encoded (Offset + 1) := '/';
            elsif Ch in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' then
               Encoded (Offset + 1) := Ch;
            else
               return "";
            end if;
         end;
      end loop;
      if Padding > 0 then
         Encoded (Value'Length + 1 .. Encoded'Last) := [others => '='];
      end if;
      declare
         Decoded : constant String := Stabbypossum_Base64.Decode (Encoded);
      begin
         Success := True;
         return Decoded;
      end;
   exception
      when others =>
         Success := False;
         return "";
   end Base64URL_Decode;


   function Data_Field_Set_Valid (Data : Stabbypossum_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Value : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Value);
      begin
         if Name not in
           "operation" | "timeline" | "entry_key" | "mutation_key" |
           "entry_id" | "object_id" | "revision" | "projection_kind" |
           "projection" | "counter"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      --  "counter" is the optional tenth field of a counter delta.
      if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value
        or else Field_Count (Data) /=
          (if Stabbypossum_JSON.Has_Field (Data, "counter") then 10 else 9)
      then
         return False;
      end if;
      Stabbypossum_JSON.Iterate (Data, Check_Field'Access);
      return Valid;
   end Data_Field_Set_Valid;

   function Page_Field_Set_Valid (Page : Stabbypossum_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Value : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Value);
      begin
         if Name not in
           "schema" | "page_id" | "generation" | "timeline" | "owner" |
           "next_page" | "count" | "newest_key" | "oldest_key" | "items"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      if Stabbypossum_JSON.Kind (Page) /= Stabbypossum_JSON.Object_Value or else Field_Count (Page) /= 10 then
         return False;
      end if;
      Stabbypossum_JSON.Iterate (Page, Check_Field'Access);
      return Valid;
   end Page_Field_Set_Valid;

   function Item_Field_Set_Valid (Item : Stabbypossum_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Value : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Value);
      begin
         if Name not in
           "entry_key" | "mutation_key" | "entry_id" | "object_id" |
           "revision" | "projection_kind" | "deleted" | "projection" |
           "source_revision"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      --  "revision" digests the projection as materialized; the optional
      --  "source_revision" is the revision of the producer's projection
      --  before counter membership was merged into it.  Items written
      --  before counters exist carry eight fields.
      if Stabbypossum_JSON.Kind (Item) /= Stabbypossum_JSON.Object_Value
        or else Field_Count (Item) /=
          (if Stabbypossum_JSON.Has_Field (Item, "source_revision")
           then 9 else 8)
      then
         return False;
      end if;
      Stabbypossum_JSON.Iterate (Item, Check_Field'Access);
      return Valid;
   end Item_Field_Set_Valid;

   function Cursor_Field_Set_Valid (Value : Stabbypossum_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Item : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Item);
      begin
         if Name not in
           "schema" | "timeline" | "owner" | "before_key" | "page_hint"
         then
            Valid := False;
         end if;
      end Check_Field;
   begin
      if Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.Object_Value
        or else Field_Count (Value) /= 5
      then
         return False;
      end if;
      Stabbypossum_JSON.Iterate (Value, Check_Field'Access);
      return Valid;
   end Cursor_Field_Set_Valid;

   function Parse_Operation
     (Name  : String;
      Value : out Mutation_Operation) return Boolean
   is
   begin
      if Name = "upsert" then
         Value := Upsert_Operation;
         return True;
      elsif Name = "delete" then
         Value := Delete_Operation;
         return True;
      end if;
      Value := Upsert_Operation;
      return False;
   end Parse_Operation;

   function Parse_Projection
     (Name  : String;
      Value : out Projection_Kind) return Boolean
   is
   begin
      if Name = "status" then
         Value := Status_Projection;
         return True;
      elsif Name = "notification" then
         Value := Notification_Projection;
         return True;
      end if;
      Value := Status_Projection;
      return False;
   end Parse_Projection;

   function Text_Digest (Text : String) return String is
     (String (GNAT.SHA256.Message_Digest'(GNAT.SHA256.Digest (Text))));

   function Projection_Digest (Projection : Stabbypossum_JSON.Value) return String is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest (Write (Projection));
   begin
      return String (Digest);
   exception
      when Storage_Error =>
         raise;
      when others =>
         return "";
   end Projection_Digest;

   function Timeline_Root (Target : Delivery_Target) return String is
      Version_Root : constant String :=
        Ada.Directories.Compose (To_String (Target.Storage_Root), "timeline-v1");
   begin
      return Ada.Directories.Compose
        (Version_Root, Timeline_Name (Target.Timeline));
   end Timeline_Root;

   function Journal_Root (Target : Delivery_Target) return String is
      Version_Root : constant String :=
        Ada.Directories.Compose
          (To_String (Target.Storage_Root), "local-delivery-journal-v1");
   begin
      return Ada.Directories.Compose
        (Version_Root, Timeline_Name (Target.Timeline));
   end Journal_Root;

   function Reservation_Root (Target : Delivery_Target) return String is
      Version_Root : constant String :=
        Ada.Directories.Compose
          (To_String (Target.Storage_Root), "local-delivery-reservations-v1");
   begin
      return Ada.Directories.Compose
        (Version_Root, Timeline_Name (Target.Timeline));
   end Reservation_Root;

   function Reservation_Path
     (Target   : Delivery_Target;
      Entry_ID : String) return String
   is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest (Entry_ID);
   begin
      return Ada.Directories.Compose
        (Reservation_Root (Target), "entry-" & String (Digest) & ".json");
   end Reservation_Path;

   function Reservation_Frontier_Path
     (Target : Delivery_Target) return String
   is
     (Ada.Directories.Compose (Reservation_Root (Target), "frontier.json"));

   function Journal_Record_Name (Mutation : Timeline_Mutation) return String is
      Digest : constant GNAT.SHA256.Message_Digest :=
        GNAT.SHA256.Digest (To_String (Mutation.Entry_ID));
   begin
      return "mutation-" & To_String (Mutation.Mutation_Key)
        & "-" & String (Digest) & ".json";
   end Journal_Record_Name;

   function Journal_Path
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation) return String
   is
     (Ada.Directories.Compose
        (Journal_Root (Target), Journal_Record_Name (Mutation)));

   function State_Target
     (Target : Delivery_Target)
      return Stabbypossum_Local_Delivery_State.State_Target
   is
     (Stabbypossum_Local_Delivery_State.Create_Target
        (Storage_Root => To_String (Target.Storage_Root),
         Timeline     => Target.Timeline,
         Owner        => To_String (Target.Owner)));

   function Head_Path (Target : Delivery_Target) return String is
     (Ada.Directories.Compose (Timeline_Root (Target), "head.json"));

   function Page_Path
     (Target  : Delivery_Target;
      Page_ID : String) return String
   is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Timeline_Root (Target), "pages"),
         "page-" & Page_ID & ".json"));

   function Gate_For (Target : Delivery_Target) return Gate_Index is
      Value : Natural := Timeline_Kind'Pos (Target.Timeline);
   begin
      for Ch of To_String (Target.Owner) loop
         Value := (Value * 33 + Character'Pos (Ch)) mod Gate_Count;
      end loop;
      return Gate_Index (Value mod Gate_Count);
   end Gate_For;

   function Federated_Target
     (Config : Stabbypossum_Server_Config.Server_Config)
      return Delivery_Target
   is
      Root : constant String := To_String (Config.Basedir);
   begin
      return
        (Storage_Root => To_Unbounded_String (Root),
         Owner        => Null_Unbounded_String,
         Timeline     => Federated_Timeline,
         Valid        => Root /= "");
   end Federated_Target;

   function User_Target
     (User     : Stabbypossum_Storage.User;
      Timeline : Timeline_Kind) return Delivery_Target
   is
      Root  : constant String := To_String (User.Basedir);
      Owner : constant String := To_String (User.UID);
      Valid : constant Boolean :=
        Timeline /= Federated_Timeline
        and then Root /= ""
        and then Stabbypossum_Local_Delivery_Helpers.Valid_Owner
          (Timeline, Owner);
   begin
      return
        (Storage_Root => To_Unbounded_String (Root),
         Owner        => To_Unbounded_String (Owner),
         Timeline     => Timeline,
         Valid        => Valid);
   end User_Target;

   function Is_Valid (Target : Delivery_Target) return Boolean is
   begin
      return Target.Valid
        and then To_String (Target.Storage_Root) /= ""
        and then Stabbypossum_Local_Delivery_Helpers.Valid_Owner
          (Target.Timeline, To_String (Target.Owner));
   end Is_Valid;

   procedure Create_Mutation
     (Target          : Delivery_Target;
      Operation       : Mutation_Operation;
      Entry_Key       : String;
      Mutation_Key    : String;
      Entry_ID        : String;
      Object_ID       : String;
      Revision        : String;
      Projection_Type : Projection_Kind;
      Projection      : Stabbypossum_JSON.Value;
      Result          : out Timeline_Mutation;
      Status          : out Decode_Status;
      Counter_Kind    : Counter_Delta_Kind := No_Counter;
      Counter_Value   : String := "")
   is
      Projection_Text : Unbounded_String;
      Projection_Copy : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Empty           : Boolean := False;
      Projection_Scan : Stabbypossum_JSON_Lexical_Boundary.Scan_Report;
   begin
      Result := Null_Mutation;
      if not Is_Valid (Target) then
         Status := Invalid_Target;
         return;
      elsif Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value then
         Status := Invalid_Field_Type;
         return;
      end if;

      Projection_Text :=
        To_Unbounded_String (Write (Projection));
      Projection_Scan :=
        Stabbypossum_JSON_Lexical_Boundary.Scan_Object
          (To_String (Projection_Text),
           Stabbypossum_JSON_Lexical_Boundary.ActivityPub_Document);
      if Projection_Scan.Status =
        Stabbypossum_JSON_Lexical_Boundary.Scan_Internal_Error
      then
         Status := Decode_Operational_Error;
         return;
      elsif Projection_Scan.Status /=
        Stabbypossum_JSON_Lexical_Boundary.Scan_OK
      then
         Status := Invalid_Mutation_Shape;
         return;
      end if;
      Projection_Copy := Read
        (To_String (Projection_Text));
      Empty := Field_Count (Projection) = 0;

      if not Stabbypossum_Local_Delivery_Helpers.Mutation_Shape_Valid
        (Operation            => Operation,
         Timeline             => Target.Timeline,
         Projection           => Projection_Type,
         Entry_Key            => Entry_Key,
         Mutation_Key         => Mutation_Key,
         Entry_ID_Length      => Entry_ID'Length,
         Object_ID_Length     => Object_ID'Length,
         Revision             => Revision,
         Projection_Is_Object => True,
         Projection_Is_Empty  => Empty,
         Projection_Bytes     => Length (Projection_Text),
         Counter_Kind         => Counter_Kind,
         Counter_Value_Length => Counter_Value'Length)
      then
         Status := Invalid_Mutation_Shape;
         return;
      elsif Operation = Upsert_Operation
        and then Counter_Kind = No_Counter
        and then Projection_Digest (Projection) /= Revision
      then
         Status := Invalid_Projection_Digest;
         return;
      end if;

      Result :=
        (Target_Timeline => Target.Timeline,
         Target_Owner    => Target.Owner,
         Operation       => Operation,
         Entry_Key       => To_Unbounded_String (Entry_Key),
         Mutation_Key    => To_Unbounded_String (Mutation_Key),
         Entry_ID        => To_Unbounded_String (Entry_ID),
         Object_ID       => To_Unbounded_String (Object_ID),
         Revision        => To_Unbounded_String (Revision),
         Projection_Type => Projection_Type,
         Projection      => Projection_Copy,
         Counter_Kind    => Counter_Kind,
         Counter_Value   => To_Unbounded_String (Counter_Value),
         Valid           => True);
      Status := Decode_OK;
   exception
      when others =>
         Result := Null_Mutation;
         Status := Decode_Operational_Error;
   end Create_Mutation;

   procedure Decode_Mutation
     (Target : Delivery_Target;
      Data   : Stabbypossum_JSON.Value;
      Result : out Timeline_Mutation;
      Status : out Decode_Status)
   is
      Operation  : Mutation_Operation := Upsert_Operation;
      Projection : Projection_Kind := Status_Projection;
      Counter_Kind  : Counter_Delta_Kind := No_Counter;
      Counter_Value : Unbounded_String := Null_Unbounded_String;
   begin
      Result := Null_Mutation;
      if not Is_Valid (Target) then
         Status := Invalid_Target;
         return;
      elsif not Data_Field_Set_Valid (Data) then
         Status := Invalid_Field_Set;
         return;
      elsif Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "operation"))
        /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "timeline"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "entry_key"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "mutation_key")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "entry_id"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "object_id"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "revision"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "projection_kind")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "projection"))
          /= Stabbypossum_JSON.Object_Value
      then
         Status := Invalid_Field_Type;
         return;
      elsif String_Field (Data, "timeline") /= Timeline_Name (Target.Timeline)
      then
         Status := Invalid_Target_Binding;
         return;
      elsif not Parse_Operation (String_Field (Data, "operation"), Operation)
        or else not Parse_Projection
          (String_Field (Data, "projection_kind"), Projection)
      then
         Status := Invalid_Mutation_Shape;
         return;
      end if;

      if Stabbypossum_JSON.Has_Field (Data, "counter") then
         declare
            Counter : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Field (Data, "counter");
         begin
            if Stabbypossum_JSON.Kind (Counter) /= Stabbypossum_JSON.Object_Value
              or else Field_Count (Counter) /= 2
              or else not Is_String_Field (Counter, "kind")
              or else not Is_String_Field (Counter, "value")
            then
               Status := Invalid_Field_Type;
               return;
            end if;
            Counter_Kind := Stabbypossum_Local_Delivery_Helpers.Counter_From_Name
              (String_Field (Counter, "kind"));
            if Counter_Kind = No_Counter then
               Status := Invalid_Mutation_Shape;
               return;
            end if;
            Counter_Value :=
              To_Unbounded_String (String_Field (Counter, "value"));
         end;
      end if;

      Create_Mutation
        (Target          => Target,
         Operation       => Operation,
         Entry_Key       => String_Field (Data, "entry_key"),
         Mutation_Key    => String_Field (Data, "mutation_key"),
         Entry_ID        => String_Field (Data, "entry_id"),
         Object_ID       => String_Field (Data, "object_id"),
         Revision        => String_Field (Data, "revision"),
         Projection_Type => Projection,
         Projection      => Stabbypossum_JSON.Field (Data, "projection"),
         Result          => Result,
         Status          => Status,
         Counter_Kind    => Counter_Kind,
         Counter_Value   => To_String (Counter_Value));
   exception
      when others =>
         Result := Null_Mutation;
         Status := Decode_Operational_Error;
   end Decode_Mutation;

   function Item_Valid
     (Target : Delivery_Target;
      Item   : Stabbypossum_JSON.Value) return Boolean
   is
      Projection_Type : Projection_Kind := Status_Projection;
      Deleted         : Boolean;
      Projection      : Stabbypossum_JSON.Value;
      Projection_Text : Unbounded_String;
      Operation       : Mutation_Operation;
   begin
      if not Item_Field_Set_Valid (Item)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "entry_key"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "mutation_key")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "entry_id"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "object_id"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "revision"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "projection_kind")) /=
          Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "deleted"))
          /= Stabbypossum_JSON.Boolean_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "projection"))
          /= Stabbypossum_JSON.Object_Value
        or else not Parse_Projection
          (String_Field (Item, "projection_kind"), Projection_Type)
        or else (Stabbypossum_JSON.Has_Field (Item, "source_revision")
                 and then not Is_String_Field (Item, "source_revision"))
      then
         return False;
      end if;

      Deleted := Boolean_Field (Item, "deleted");
      Operation :=
        (if Deleted then Delete_Operation else Upsert_Operation);
      Projection := Stabbypossum_JSON.Field (Item, "projection");
      Projection_Text :=
        To_Unbounded_String (Write (Projection));

      if not Stabbypossum_Local_Delivery_Helpers.Mutation_Shape_Valid
        (Operation            => Operation,
         Timeline             => Target.Timeline,
         Projection           => Projection_Type,
         Entry_Key            => String_Field (Item, "entry_key"),
         Mutation_Key         => String_Field (Item, "mutation_key"),
         Entry_ID_Length      => String_Field (Item, "entry_id")'Length,
         Object_ID_Length     => String_Field (Item, "object_id")'Length,
         Revision             => String_Field (Item, "revision"),
         Projection_Is_Object => True,
         Projection_Is_Empty  => Field_Count (Projection) = 0,
         Projection_Bytes     => Length (Projection_Text))
      then
         return False;
      end if;

      return Deleted
        or else Projection_Digest (Projection) = String_Field (Item, "revision");
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Item_Valid;

   function Page_Valid
     (Target        : Delivery_Target;
      Page          : Stabbypossum_JSON.Value;
      Encoded_Bytes : Natural) return Boolean
   is
      Page_ID     : constant String := String_Field (Page, "page_id");
      Next_Page   : constant String := String_Field (Page, "next_page");
      Newest      : constant String := String_Field (Page, "newest_key");
      Oldest      : constant String := String_Field (Page, "oldest_key");
      Count       : Natural;
      Items       : Stabbypossum_JSON.Value;
      Previous_Key : Unbounded_String;
      Seen_IDs    : Text_Vectors.Vector;
   begin
      if Encoded_Bytes > Stabbypossum_Local_Delivery_Helpers.Max_Page_Bytes
        or else not Page_Field_Set_Valid (Page)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "schema"))
          /= Stabbypossum_JSON.Integer_Value
        or else Natural_Field (Page, "schema") /= Schema
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "generation")) /=
          Stabbypossum_JSON.Integer_Value
        or else Natural_Field (Page, "generation") = 0
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "count"))
          /= Stabbypossum_JSON.Integer_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "items"))
          /= Stabbypossum_JSON.Array_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "page_id"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "timeline"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "owner"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "next_page"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "newest_key"))
          /= Stabbypossum_JSON.String_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Page, "oldest_key"))
          /= Stabbypossum_JSON.String_Value
        or else not Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key (Page_ID)
        or else String_Field (Page, "timeline") /= Timeline_Name (Target.Timeline)
        or else String_Field (Page, "owner") /= To_String (Target.Owner)
        or else
          (Next_Page /= ""
           and then not Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
             (Next_Page))
        or else (Next_Page /= "" and then Next_Page >= Page_ID)
      then
         return False;
      end if;

      Count := Natural_Field (Page, "count");
      Items := Stabbypossum_JSON.Field (Page, "items");
      if Count /= Length (Items)
        or else Count = 0
        or else Count > Stabbypossum_Local_Delivery_Helpers.Max_Items_Per_Page
      then
         return False;
      end if;

      for Index in 1 .. Length (Items) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
            Key  : constant String := String_Field (Item, "entry_key");
            ID   : constant String := String_Field (Item, "entry_id");
         begin
            if not Item_Valid (Target, Item)
              or else
                (Index > 1 and then Key >= To_String (Previous_Key))
            then
               return False;
            end if;
            for Existing of Seen_IDs loop
               if Existing = ID then
                  return False;
               end if;
            end loop;
            Seen_IDs.Append (ID);
            Previous_Key := To_Unbounded_String (Key);
         end;
      end loop;

      return Newest = String_Field (Get (Items, 1), "entry_key")
        and then Oldest =
          String_Field (Get (Items, Length (Items)), "entry_key");
   exception
      when Storage_Error =>
         raise;
      when others =>
         return False;
   end Page_Valid;

   procedure Load_Page_File
     (Target : Delivery_Target;
      Path   : String;
      Expected_Page_ID : String;
      Page   : out Stabbypossum_JSON.Value;
      Status : out Load_Status)
   is
      Raw         : Unbounded_String;
      Read_Status : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Page := Stabbypossum_JSON.Create_Null;
      Stabbypossum_FS.Read_Exact_File_Under
        (Root    => To_String (Target.Storage_Root),
         Path    => Path,
         Maximum => Stabbypossum_Local_Delivery_Helpers.Max_Page_Bytes,
         Value   => Raw,
         Status  => Read_Status);
      case Read_Status is
         when Stabbypossum_FS.Read_Too_Large =>
            Status := Load_Invalid;
            return;
         when Stabbypossum_FS.Read_Not_Found =>
            Status := Load_Missing;
            return;
         when Stabbypossum_FS.Read_Failed =>
            Status := Load_IO_Error;
            return;
         when Stabbypossum_FS.Read_Succeeded =>
            null;
      end case;

      declare
         Scan : constant Stabbypossum_JSON_Lexical_Boundary.Scan_Report :=
           Stabbypossum_JSON_Lexical_Boundary.Scan_Object
             (To_String (Raw),
              Stabbypossum_JSON_Lexical_Boundary.Timeline_Page);
      begin
         if Scan.Status =
           Stabbypossum_JSON_Lexical_Boundary.Scan_Internal_Error
         then
            Status := Load_IO_Error;
            return;
         elsif Scan.Status /= Stabbypossum_JSON_Lexical_Boundary.Scan_OK then
            Status := Load_Invalid;
            return;
         end if;
      end;

      begin
         Page := Read (To_String (Raw));
      exception
         when Stabbypossum_JSON.Invalid_JSON =>
            Page := Stabbypossum_JSON.Create_Null;
            Status := Load_Invalid;
            return;
         when others =>
            Page := Stabbypossum_JSON.Create_Null;
            Status := Load_IO_Error;
            return;
      end;
      if Page_Valid (Target, Page, Length (Raw))
        and then
          (Expected_Page_ID = ""
           or else String_Field (Page, "page_id") = Expected_Page_ID)
      then
         Status := Load_OK;
      else
         Page := Stabbypossum_JSON.Create_Null;
         Status := Load_Invalid;
      end if;
   exception
      when others =>
         Page := Stabbypossum_JSON.Create_Null;
         Status := Load_IO_Error;
   end Load_Page_File;

   function Make_Item (Mutation : Timeline_Mutation) return Stabbypossum_JSON.Value is
      Item : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Item, "entry_key", To_String (Mutation.Entry_Key));
      Stabbypossum_JSON.Set_Field (Item, "mutation_key", To_String (Mutation.Mutation_Key));
      Stabbypossum_JSON.Set_Field (Item, "entry_id", To_String (Mutation.Entry_ID));
      Stabbypossum_JSON.Set_Field (Item, "object_id", To_String (Mutation.Object_ID));
      Stabbypossum_JSON.Set_Field (Item, "revision", To_String (Mutation.Revision));
      Stabbypossum_JSON.Set_Field (Item, "projection_kind", Projection_Name (Mutation.Projection_Type));
      Stabbypossum_JSON.Set_Field (Item, "deleted", Mutation.Operation = Delete_Operation);
      Stabbypossum_JSON.Set_Field (Item, "projection", Mutation.Projection);
      Stabbypossum_JSON.Set_Field (Item, "source_revision", To_String (Mutation.Revision));
      return Item;
   end Make_Item;

   function Counter_Data (Mutation : Timeline_Mutation) return Stabbypossum_JSON.Value is
      Counter : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field
        (Counter, "kind",
         Stabbypossum_Local_Delivery_Helpers.Counter_Name (Mutation.Counter_Kind));
      Stabbypossum_JSON.Set_Field (Counter, "value", To_String (Mutation.Counter_Value));
      return Counter;
   end Counter_Data;

   function Source_Revision (Item : Stabbypossum_JSON.Value) return String is
     (if Stabbypossum_JSON.Has_Field (Item, "source_revision")
      then String_Field (Item, "source_revision")
      else String_Field (Item, "revision"));

   function Effective_Mutation
     (Mutation : Timeline_Mutation;
      Revision : String) return Timeline_Mutation
   is
      Result : Timeline_Mutation := Mutation;
   begin
      Result.Revision := To_Unbounded_String (Revision);
      return Result;
   end Effective_Mutation;

   --  Merge one counter delta into a status projection.  Members keep their
   --  insertion order, so the result is a deterministic function of the
   --  journal order; a member already present (or already absent) leaves
   --  the projection unchanged and Changed False.
   procedure Merge_Counter
     (Projection : in out Stabbypossum_JSON.Value;
      Kind       : Counter_Delta_Kind;
      Member     : String;
      Before     : out Natural;
      After      : out Natural;
      Changed    : out Boolean)
   is
      Array_Name : constant String :=
        Stabbypossum_Local_Delivery_Helpers.Counter_Array_Name (Kind);
      Existing : constant Stabbypossum_JSON.Value :=
        (if Stabbypossum_JSON.Has_Field (Projection, Array_Name)
           and then Stabbypossum_JSON.Kind
             (Stabbypossum_JSON.Field (Projection, Array_Name)) =
               Stabbypossum_JSON.Array_Value
         then Stabbypossum_JSON.Field (Projection, Array_Name)
         else Stabbypossum_JSON.Create_Array);
      Rebuilt : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Members : Natural := 0;
      Present : Boolean := False;
      Action  : Stabbypossum_Local_Delivery_Helpers.Merge_Action;
   begin
      for Index in 1 .. Length (Existing) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (Existing, Index);
         begin
            if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
               Members := Members + 1;
               if String'(Stabbypossum_JSON.Get (Item)) = Member then
                  Present := True;
               end if;
            end if;
         end;
      end loop;
      Before := Members;
      Action := Stabbypossum_Local_Delivery_Helpers.Decide_Merge
        (Kind, Present,
         Natural'Min
           (Members, Stabbypossum_Local_Delivery_Helpers.Max_Counter_Members));
      if Action = Stabbypossum_Local_Delivery_Helpers.Keep_Members then
         After := Members;
         Changed := False;
         return;
      end if;
      for Index in 1 .. Length (Existing) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (Existing, Index);
         begin
            if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
              and then
                (Action = Stabbypossum_Local_Delivery_Helpers.Insert_Member
                 or else String'(Stabbypossum_JSON.Get (Item)) /= Member)
            then
               Append (Rebuilt, Item);
            end if;
         end;
      end loop;
      if Action = Stabbypossum_Local_Delivery_Helpers.Insert_Member then
         Append (Rebuilt, Stabbypossum_JSON.Create (Member));
      end if;
      After := Length (Rebuilt);
      Stabbypossum_JSON.Set_Field (Projection, Array_Name, Rebuilt);
      Stabbypossum_JSON.Set_Field
        (Projection,
         Stabbypossum_Local_Delivery_Helpers.Counter_Count_Name (Kind),
         Integer (After));
      Changed := True;
   end Merge_Counter;

   --  A producer's fresh projection (Create/Update) knows nothing about the
   --  members accumulated by deltas: the entry already in the page is the
   --  truth for them and wins over an absent or empty array.
   procedure Carry_Counters
     (Existing   : Stabbypossum_JSON.Value;
      Projection : in out Stabbypossum_JSON.Value)
   is
      Kinds : constant array (1 .. 3) of Counter_Delta_Kind :=
        [Stabbypossum_Local_Delivery_Helpers.Add_Star,
         Stabbypossum_Local_Delivery_Helpers.Add_Reblog,
         Stabbypossum_Local_Delivery_Helpers.Add_Reply];
   begin
      for Kind of Kinds loop
         declare
            Array_Name : constant String :=
              Stabbypossum_Local_Delivery_Helpers.Counter_Array_Name (Kind);
            Carried : constant Stabbypossum_JSON.Value :=
              (if Stabbypossum_JSON.Has_Field (Existing, Array_Name)
                 and then Stabbypossum_JSON.Kind
                   (Stabbypossum_JSON.Field (Existing, Array_Name)) =
                     Stabbypossum_JSON.Array_Value
               then Stabbypossum_JSON.Field (Existing, Array_Name)
               else Stabbypossum_JSON.Create_Array);
            Fresh : constant Stabbypossum_JSON.Value :=
              (if Stabbypossum_JSON.Has_Field (Projection, Array_Name)
                 and then Stabbypossum_JSON.Kind
                   (Stabbypossum_JSON.Field (Projection, Array_Name)) =
                     Stabbypossum_JSON.Array_Value
               then Stabbypossum_JSON.Field (Projection, Array_Name)
               else Stabbypossum_JSON.Create_Array);
         begin
            if Length (Carried) > 0 and then Length (Fresh) = 0 then
               Stabbypossum_JSON.Set_Field (Projection, Array_Name, Carried);
               Stabbypossum_JSON.Set_Field
                 (Projection,
                  Stabbypossum_Local_Delivery_Helpers.Counter_Count_Name (Kind),
                  Integer (Length (Carried)));
            end if;
         end;
      end loop;
   end Carry_Counters;

   --  The page item replacing Existing.  A delta edits Existing in place;
   --  a status upsert carries the members Existing accumulated.  In both
   --  cases "revision" digests the projection as materialized and
   --  "source_revision" keeps the producer's revision for replay checks.
   function Merged_Item
     (Existing : Stabbypossum_JSON.Value;
      Mutation : Timeline_Mutation;
      Before   : out Natural;
      After    : out Natural;
      Changed  : out Boolean) return Stabbypossum_JSON.Value
   is
      Item : Stabbypossum_JSON.Value := Make_Item (Mutation);
      Projection : Stabbypossum_JSON.Value;
   begin
      Before := 0;
      After := 0;
      Changed := False;
      if Mutation.Counter_Kind /= No_Counter then
         Item := Existing;
         if Boolean_Field (Existing, "deleted") then
            return Item;
         end if;
         Projection := Stabbypossum_JSON.Field (Existing, "projection");
         Stabbypossum_Legacy_Fields.Upgrade_Projection (Projection);
         Merge_Counter
           (Projection, Mutation.Counter_Kind,
            To_String (Mutation.Counter_Value), Before, After, Changed);
         if not Changed then
            return Item;
         end if;
         declare
            Text : constant String := Write (Projection);  -- once: size and digest
         begin
            if Text'Length >
              Stabbypossum_Local_Delivery_Helpers.Max_Projection_Bytes
            then
               Changed := False;
               After := Before;
               return Item;
            end if;
            Stabbypossum_JSON.Set_Field
              (Item, "mutation_key", To_String (Mutation.Mutation_Key));
            Stabbypossum_JSON.Set_Field (Item, "projection", Projection);
            Stabbypossum_JSON.Set_Field (Item, "revision", Text_Digest (Text));
         end;
         Stabbypossum_JSON.Set_Field
           (Item, "source_revision", Source_Revision (Existing));
         return Item;
      elsif Mutation.Operation = Upsert_Operation
        and then Mutation.Projection_Type = Status_Projection
        and then not Boolean_Field (Existing, "deleted")
        and then String_Field (Existing, "projection_kind") = "status"
      then
         Projection := Mutation.Projection;
         declare
            Stored : Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Field (Existing, "projection");
         begin
            Stabbypossum_Legacy_Fields.Upgrade_Projection (Stored);
            Carry_Counters (Stored, Projection);
         end;
         declare
            Text : constant String := Write (Projection);  -- once: size and digest
         begin
            if Text'Length <=
              Stabbypossum_Local_Delivery_Helpers.Max_Projection_Bytes
            then
               Stabbypossum_JSON.Set_Field (Item, "projection", Projection);
               Stabbypossum_JSON.Set_Field (Item, "revision", Text_Digest (Text));
            end if;
         end;
      end if;
      return Item;
   end Merged_Item;

   procedure Log_Counter
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Event    : String;
      Reason   : String;
      Before   : Natural;
      After    : Natural;
      Warn     : Boolean := False)
   is
      Extra : constant String :=
        Stabbypossum_Log.Field ("timeline", Timeline_Name (Target.Timeline))
        & Stabbypossum_Log.Field ("owner", To_String (Target.Owner))
        & Stabbypossum_Log.Field
          ("kind",
           Stabbypossum_Local_Delivery_Helpers.Counter_Name
             (Mutation.Counter_Kind))
        & Stabbypossum_Log.Field ("entry-id", To_String (Mutation.Entry_ID))
        & Stabbypossum_Log.Field ("member", To_String (Mutation.Counter_Value))
        & Stabbypossum_Log.Field ("members-before", Before)
        & Stabbypossum_Log.Field ("members-after", After)
        & Stabbypossum_Log.Field ("retry", "false");
      Required : constant String :=
        "timeline,owner,kind,entry-id,member,members-before,members-after,"
        & "retry";
   begin
      if Warn then
         Stabbypossum_Log.Warn_XULF
           (Context => "local.delivery",
            Event   => Event,
            Reason  => Reason,
            File    => "src/storage/stabbypossum_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-4b7d2e91-8c35-4f6a-b1e0-93d7a5c2f814",
            Extra   => Extra,
            Required_Fields => Required);
      else
         Stabbypossum_Log.Info_XULF
           (Context => "local.delivery",
            Event   => Event,
            Reason  => Reason,
            File    => "src/storage/stabbypossum_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-2f8a6c13-5e47-4d9b-a2c1-7b0e4f9d3a56",
            Extra   => Extra,
            Required_Fields => Required);
      end if;
   end Log_Counter;

   function Mutation_Data (Mutation : Timeline_Mutation) return Stabbypossum_JSON.Value is
      Data : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Data, "operation",
         Stabbypossum_Local_Delivery_Helpers.Operation_Name (Mutation.Operation));
      Stabbypossum_JSON.Set_Field (Data, "timeline", Timeline_Name (Mutation.Target_Timeline));
      Stabbypossum_JSON.Set_Field (Data, "entry_key", To_String (Mutation.Entry_Key));
      Stabbypossum_JSON.Set_Field (Data, "mutation_key", To_String (Mutation.Mutation_Key));
      Stabbypossum_JSON.Set_Field (Data, "entry_id", To_String (Mutation.Entry_ID));
      Stabbypossum_JSON.Set_Field (Data, "object_id", To_String (Mutation.Object_ID));
      Stabbypossum_JSON.Set_Field (Data, "revision", To_String (Mutation.Revision));
      Stabbypossum_JSON.Set_Field (Data, "projection_kind", Projection_Name (Mutation.Projection_Type));
      Stabbypossum_JSON.Set_Field (Data, "projection", Mutation.Projection);
      if Mutation.Counter_Kind /= No_Counter then
         Stabbypossum_JSON.Set_Field (Data, "counter", Counter_Data (Mutation));
      end if;
      return Data;
   end Mutation_Data;

   function Make_Journal_Record
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation) return Stabbypossum_JSON.Value
   is
      Record_Value : Stabbypossum_JSON.Value := Mutation_Data (Mutation);
   begin
      Stabbypossum_JSON.Set_Field (Record_Value, "schema", Schema);
      Stabbypossum_JSON.Set_Field (Record_Value, "owner", To_String (Target.Owner));
      return Record_Value;
   end Make_Journal_Record;

   function Make_State_Record
     (Target                : Delivery_Target;
      Mutation              : Timeline_Mutation;
      Accounting_Generation : Natural;
      Journal_Count_After   : Natural;
      Live_Count_After      : Natural;
      High_Water_After      : String) return Stabbypossum_JSON.Value
   is
      Value : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Value, "schema", Integer'(1));
      Stabbypossum_JSON.Set_Field (Value, "accounting_generation", Accounting_Generation);
      Stabbypossum_JSON.Set_Field (Value, "journal_count_after", Journal_Count_After);
      Stabbypossum_JSON.Set_Field (Value, "live_count_after", Live_Count_After);
      Stabbypossum_JSON.Set_Field (Value, "high_water_after", High_Water_After);
      Stabbypossum_JSON.Set_Field (Value, "mutation", Make_Journal_Record (Target, Mutation));
      return Value;
   end Make_State_Record;

   function State_Metadata
     (Mutation              : Timeline_Mutation;
      Accounting_Generation : Natural;
      Journal_Count_After   : Natural;
      Live_Count_After      : Natural;
      High_Water_After      : String)
      return Stabbypossum_Local_Delivery_State.Entry_Metadata
   is
     ((Entry_ID          => Mutation.Entry_ID,
       Object_ID         => Mutation.Object_ID,
       Entry_Key         => Mutation.Entry_Key,
       Mutation_Key      => Mutation.Mutation_Key,
       Revision          => Mutation.Revision,
       Operation         => Mutation.Operation,
       Accounting_Generation => Accounting_Generation,
       Journal_Count_After => Journal_Count_After,
       Live_Count_After  => Live_Count_After,
       High_Water_After  => To_Unbounded_String (High_Water_After),
       Ambiguous         => False,
       Valid             => True));

   function Journal_Field_Set_Valid (Value : Stabbypossum_JSON.Value) return Boolean is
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
   end Journal_Field_Set_Valid;

   procedure Decode_Journal_Record
     (Target : Delivery_Target;
      Value  : Stabbypossum_JSON.Value;
      Result : out Timeline_Mutation;
      Status : out Decode_Status)
   is
      Data : Stabbypossum_JSON.Value := Create_Object;
   begin
      Result := Null_Mutation;
      if not Journal_Field_Set_Valid (Value)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "schema"))
          /= Stabbypossum_JSON.Integer_Value
        or else Natural_Field (Value, "schema") /= Schema
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "owner"))
          /= Stabbypossum_JSON.String_Value
        or else String_Field (Value, "owner") /= To_String (Target.Owner)
      then
         Status := Invalid_Field_Set;
         return;
      end if;

      Stabbypossum_JSON.Set_Field (Data, "operation", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (Value,
        "operation")));
      Stabbypossum_JSON.Set_Field (Data, "timeline", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (Value,
        "timeline")));
      Stabbypossum_JSON.Set_Field (Data, "entry_key", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (Value,
        "entry_key")));
      Stabbypossum_JSON.Set_Field (Data, "mutation_key", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (
        Value,
        "mutation_key")));
      Stabbypossum_JSON.Set_Field (Data, "entry_id", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (Value,
        "entry_id")));
      Stabbypossum_JSON.Set_Field (Data, "object_id", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (Value,
        "object_id")));
      Stabbypossum_JSON.Set_Field (Data, "revision", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (Value,
        "revision")));
      Stabbypossum_JSON.Set_Field (Data, "projection_kind", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (
        Value,
        "projection_kind")));
      Stabbypossum_JSON.Set_Field (Data, "projection", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (
        Value,
        "projection")));
      if Stabbypossum_JSON.Has_Field (Value, "counter") then
         Stabbypossum_JSON.Set_Field (Data, "counter", Stabbypossum_JSON.Value'(Stabbypossum_JSON.Field (
           Value,
           "counter")));
      end if;
      Decode_Mutation (Target, Data, Result, Status);
   exception
      when others =>
         Result := Null_Mutation;
         Status := Decode_Operational_Error;
   end Decode_Journal_Record;

   procedure Publish_Journal
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Status   : out Journal_Publish_Status)
   is
      Path     : constant String := Journal_Path (Target, Mutation);
      Expected : constant String :=
        Write (Make_Journal_Record (Target, Mutation));
      Write_Status : Stabbypossum_FS.Mutation_Status;
      Existing     : Unbounded_String;
      Read_Status  : Stabbypossum_FS.Bounded_Read_Status;
      Durable_State : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      State_Status  : Stabbypossum_Local_Delivery_State.Read_Status;
      Active_Status : Stabbypossum_Local_Delivery_State.Activation_Status;
   begin
      Stabbypossum_Local_Delivery_State.Activation
        (State_Target (Target), Active_Status);
      if Active_Status = Stabbypossum_Local_Delivery_State.State_Not_Active then
         Status := Journal_Publish_Not_Recovered;
      elsif Active_Status /= Stabbypossum_Local_Delivery_State.State_Active then
         Status := Journal_Publish_IO_Error;
      else
         Stabbypossum_Local_Delivery_State.Lookup
           (State_Target (Target),
            To_String (Mutation.Entry_ID),
            To_String (Mutation.Object_ID),
            Durable_State, State_Status);
         if State_Status = Stabbypossum_Local_Delivery_State.State_Found then
            declare
               Binding : constant
                 Stabbypossum_Local_Delivery_Helpers.Identity_Binding_Decision :=
                   Stabbypossum_Local_Delivery_Helpers.Decide_Identity_Binding
                     (Existing              => True,
                      Existing_Entry_Key    =>
                        To_String (Durable_State.Entry_Key),
                      Existing_Object_ID    =>
                        To_String (Durable_State.Object_ID),
                      Existing_Mutation_Key =>
                        To_String (Durable_State.Mutation_Key),
                      Incoming_Entry_Key    =>
                        To_String (Mutation.Entry_Key),
                      Incoming_Object_ID    =>
                        To_String (Mutation.Object_ID),
                      Incoming_Mutation_Key =>
                        To_String (Mutation.Mutation_Key));
            begin
               if Durable_State.Ambiguous
                 or else Binding =
                   Stabbypossum_Local_Delivery_Helpers.Reject_Identity_Conflict
               then
                  Status := Journal_Publish_Conflict;
               elsif Binding = Stabbypossum_Local_Delivery_Helpers
                 .Acknowledge_Stale_Identity
               then
                  Status := Journal_Publish_Stale;
               else
                  Status := Journal_Present;
               end if;
            end;
         elsif State_Status = Stabbypossum_Local_Delivery_State.State_Missing then
            Stabbypossum_Local_Delivery_State.Lookup_Key
              (State_Target (Target), To_String (Mutation.Entry_Key),
               Durable_State, State_Status);
            if State_Status = Stabbypossum_Local_Delivery_State.State_Found then
               Status := Journal_Publish_Conflict;
            elsif State_Status /= Stabbypossum_Local_Delivery_State.State_Missing
            then
               Status := Journal_Publish_IO_Error;
            else
               Status := Journal_Published;
            end if;
         elsif State_Status = Stabbypossum_Local_Delivery_State.State_Invalid then
            Status := Journal_Publish_Conflict;
         else
            Status := Journal_Publish_IO_Error;
         end if;

         if Status not in Journal_Published | Journal_Present then
            null;
         else
            Stabbypossum_FS.Write_Durable_New_Storage_File_Under
              (Root   => To_String (Target.Storage_Root),
               Path   => Path,
               Value  => Expected,
               Status => Write_Status);

            if Write_Status = Stabbypossum_FS.Mutation_Succeeded then
               Status := Journal_Published;
            elsif Write_Status in
              Stabbypossum_FS.Target_Exists | Stabbypossum_FS.Ambiguous_Result
            then
               Stabbypossum_FS.Read_Exact_File_Under
              (Root    => To_String (Target.Storage_Root),
               Path    => Path,
               Maximum => Stabbypossum_Local_Delivery_Helpers
                 .Max_Journal_Record_Bytes,
               Value   => Existing,
               Status  => Read_Status);
            if Read_Status = Stabbypossum_FS.Read_Succeeded
              and then To_String (Existing) = Expected
            then
               Status := Journal_Present;
            elsif Read_Status in
              Stabbypossum_FS.Read_Too_Large | Stabbypossum_FS.Read_Succeeded
            then
               Status := Journal_Publish_Conflict;
            else
               Status := Journal_Publish_IO_Error;
            end if;
            else
               Status := Journal_Publish_IO_Error;
            end if;
         end if;
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "local-delivery.journal",
         Event   => "publish",
         Reason  =>
           (case Status is
              when Journal_Published => "record-published",
              when Journal_Present => "idempotent-replay",
              when Journal_Publish_Not_Recovered => "journal-not-recovered",
              when Journal_Publish_Stale => "older-identity-mutation",
              when Journal_Publish_Conflict => "record-conflict",
              when Journal_Publish_IO_Error => "io-error"),
         File    => "src/storage/stabbypossum_local_delivery.adb",
         Line    => 1,
         Site    => "xulf-30b5f4a6-f4cd-4d0f-a85c-fdf62f88486d",
         Extra   =>
           Stabbypossum_Log.Field ("timeline", Timeline_Name (Target.Timeline))
           & Stabbypossum_Log.Field
             ("owner", (if To_String (Target.Owner) = ""
                        then "n/a" else To_String (Target.Owner)))
           & Stabbypossum_Log.Field
             ("operation",
              Stabbypossum_Local_Delivery_Helpers.Operation_Name
                (Mutation.Operation))
           & Stabbypossum_Log.Field
             ("entry-key", To_String (Mutation.Entry_Key))
           & Stabbypossum_Log.Field
             ("mutation-key", To_String (Mutation.Mutation_Key))
           & Stabbypossum_Log.Field
             ("retry", (if Status = Journal_Publish_IO_Error
                        then "true" else "false")),
         Required_Fields =>
           "timeline,owner,operation,entry-key,mutation-key,retry");
   exception
      when others =>
         Status := Journal_Publish_IO_Error;
   end Publish_Journal;

   procedure Load_Journal_Mutation
     (Target   : Delivery_Target;
      Path     : String;
      Mutation : out Timeline_Mutation;
      Status   : out Load_Status)
   is
      Raw         : Unbounded_String;
      Read_Status : Stabbypossum_FS.Bounded_Read_Status;
      Value       : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Decode      : Decode_Status;
   begin
      Mutation := Null_Mutation;
      Stabbypossum_FS.Read_Exact_File_Under
        (Root    => To_String (Target.Storage_Root),
         Path    => Path,
         Maximum => Stabbypossum_Local_Delivery_Helpers.Max_Journal_Record_Bytes,
         Value   => Raw,
         Status  => Read_Status);
      case Read_Status is
         when Stabbypossum_FS.Read_Succeeded => null;
         when Stabbypossum_FS.Read_Not_Found =>
            Status := Load_Missing;
            return;
         when Stabbypossum_FS.Read_Too_Large =>
            Status := Load_Invalid;
            return;
         when Stabbypossum_FS.Read_Failed =>
            Status := Load_IO_Error;
            return;
      end case;

      declare
         Scan : constant Stabbypossum_JSON_Lexical_Boundary.Scan_Report :=
           Stabbypossum_JSON_Lexical_Boundary.Scan_Object
             (To_String (Raw),
              Stabbypossum_JSON_Lexical_Boundary.ActivityPub_Document);
      begin
         if Scan.Status = Stabbypossum_JSON_Lexical_Boundary.Scan_Internal_Error
         then
            Status := Load_IO_Error;
            return;
         elsif Scan.Status /= Stabbypossum_JSON_Lexical_Boundary.Scan_OK then
            Status := Load_Invalid;
            return;
         end if;
      end;

      begin
         Value := Read (To_String (Raw));
      exception
         when Stabbypossum_JSON.Invalid_JSON =>
            Status := Load_Invalid;
            return;
         when others =>
            Status := Load_IO_Error;
            return;
      end;
      Decode_Journal_Record (Target, Value, Mutation, Decode);
      if Decode = Decode_OK
        and then Ada.Directories.Simple_Name (Path) =
          Journal_Record_Name (Mutation)
      then
         Status := Load_OK;
      elsif Decode = Decode_Operational_Error then
         Status := Load_IO_Error;
      else
         Mutation := Null_Mutation;
         Status := Load_Invalid;
      end if;
   exception
      when others =>
         Mutation := Null_Mutation;
         Status := Load_IO_Error;
   end Load_Journal_Mutation;

   function Make_Page
     (Target     : Delivery_Target;
      Page_ID    : String;
      Generation : Positive;
      Next_Page  : String;
      Items      : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value
   is
      Page : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Page, "schema", Schema);
      Stabbypossum_JSON.Set_Field (Page, "page_id", Page_ID);
      Stabbypossum_JSON.Set_Field (Page, "generation", Integer (Generation));
      Stabbypossum_JSON.Set_Field (Page, "timeline", Timeline_Name (Target.Timeline));
      Stabbypossum_JSON.Set_Field (Page, "owner", To_String (Target.Owner));
      Stabbypossum_JSON.Set_Field (Page, "next_page", Next_Page);
      Stabbypossum_JSON.Set_Field (Page, "count", Integer (Length (Items)));
      Stabbypossum_JSON.Set_Field (Page, "newest_key", String_Field (Get (Items, 1), "entry_key"));
      Stabbypossum_JSON.Set_Field (Page, "oldest_key", String_Field (Get (Items, Length (Items)),
        "entry_key"));
      Stabbypossum_JSON.Set_Field (Page, "items", Items);
      return Page;
   end Make_Page;

   function Save_Page
     (Target    : Delivery_Target;
      Path      : String;
      Page      : Stabbypossum_JSON.Value;
      Encoded   : String;
      Overwrite : Boolean) return Boolean
   is
   begin
      return Encoded'Length <=
          Stabbypossum_Local_Delivery_Helpers.Max_Page_Bytes
        and then Page_Valid (Target, Page, Encoded'Length)
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Root      => To_String (Target.Storage_Root),
           Path      => Path,
           Value     => Encoded,
           Overwrite => Overwrite);
   exception
      when others =>
         return False;
   end Save_Page;

   function Save_Page
     (Target    : Delivery_Target;
      Path      : String;
      Page      : Stabbypossum_JSON.Value;
      Overwrite : Boolean) return Boolean
   is
     (Save_Page (Target, Path, Page, Write (Page), Overwrite));

   function Ensure_Archive
     (Target : Delivery_Target;
      Page   : Stabbypossum_JSON.Value) return Boolean
   is
      Page_ID : constant String := String_Field (Page, "page_id");
      Path    : constant String := Page_Path (Target, Page_ID);
      Encoded : constant String := Write (Page);
      Existing : Stabbypossum_JSON.Value;
      Load     : Load_Status;
      Write_Status : Stabbypossum_FS.Mutation_Status;
   begin
      if Encoded'Length > Stabbypossum_Local_Delivery_Helpers.Max_Page_Bytes
        or else not Page_Valid (Target, Page, Encoded'Length)
      then
         return False;
      end if;

      Stabbypossum_FS.Write_Durable_New_Storage_File_Under
        (Root   => To_String (Target.Storage_Root),
         Path   => Path,
         Value  => Encoded,
         Status => Write_Status);
      case Write_Status is
         when Stabbypossum_FS.Mutation_Succeeded =>
            return True;
         when Stabbypossum_FS.Target_Exists =>
            Load_Page_File (Target, Path, Page_ID, Existing, Load);
            return Load = Load_OK
              and then Write (Existing) = Encoded;
         when Stabbypossum_FS.Source_Missing
            | Stabbypossum_FS.Directory_Not_Empty
            | Stabbypossum_FS.Invalid_Path
            | Stabbypossum_FS.IO_Failure
            | Stabbypossum_FS.Ambiguous_Result =>
            return False;
      end case;
   exception
      when others =>
         return False;
   end Ensure_Archive;

   function Sorted_With
     (Items : Stabbypossum_JSON.Value;
      Item  : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value
   is
      Result   : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Inserted : Boolean := False;
      New_Key  : constant String := String_Field (Item, "entry_key");
   begin
      for Index in 1 .. Length (Items) loop
         declare
            Existing : constant Stabbypossum_JSON.Value := Get (Items, Index);
         begin
            if not Inserted
              and then New_Key > String_Field (Existing, "entry_key")
            then
               Append (Result, Item);
               Inserted := True;
            end if;
            Append (Result, Existing);
         end;
      end loop;
      if not Inserted then
         Append (Result, Item);
      end if;
      return Result;
   end Sorted_With;

   function Replaced_With
     (Items      : Stabbypossum_JSON.Value;
      Entry_ID   : String;
      Replacement : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
   begin
      for Index in 1 .. Length (Items) loop
         declare
            Existing : constant Stabbypossum_JSON.Value := Get (Items, Index);
         begin
            if String_Field (Existing, "entry_id") = Entry_ID then
               Append (Result, Replacement);
            else
               Append (Result, Existing);
            end if;
         end;
      end loop;
      return Result;
   end Replaced_With;

   function Slice
     (Items : Stabbypossum_JSON.Value;
      First : Positive;
      Last  : Natural) return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
   begin
      if Last >= First then
         for Index in First .. Last loop
            Append (Result, Get (Items, Index));
         end loop;
      end if;
      return Result;
   end Slice;

   procedure Store_New_Entry
     (Target       : Delivery_Target;
      Mutation     : Timeline_Mutation;
      Head         : Stabbypossum_JSON.Value;
      Head_Missing : Boolean;
      Status       : out Apply_Status)
   is
      Item : constant Stabbypossum_JSON.Value := Make_Item (Mutation);
   begin
      if Head_Missing then
         declare
            Items : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
            Page  : Stabbypossum_JSON.Value;
         begin
            Append (Items, Item);
            Page := Make_Page
              (Target, To_String (Mutation.Entry_Key), 1, "", Items);
            Status :=
              (if Save_Page (Target, Head_Path (Target), Page, True)
               then Mutation_Applied else Timeline_IO_Error);
            return;
         end;
      end if;

      declare
         Current      : Stabbypossum_JSON.Value := Head;
         Current_Path : Unbounded_String :=
           To_Unbounded_String (Head_Path (Target));
         Is_Head      : Boolean := True;
      begin
         for Hop in 1 .. Maximum_Page_Hops loop
            declare
               Items   : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Current, "items");
               Oldest  : constant String := String_Field (Current, "oldest_key");
               Next_ID : constant String := String_Field (Current, "next_page");
               Key     : constant String := To_String (Mutation.Entry_Key);
               This_Page : constant Boolean :=
                 Stabbypossum_Local_Delivery_Helpers.Page_Receives_New_Key
                   (Key, Oldest, Next_ID);
            begin
               if This_Page then
                  declare
                     Combined : constant Stabbypossum_JSON.Value := Sorted_With (Items, Item);
                     Candidate : constant Stabbypossum_JSON.Value := Make_Page
                       (Target,
                        (if Is_Head then
                           Stabbypossum_Local_Delivery_Helpers.Head_Page_ID
                             (String_Field (Current, "page_id"),
                              String_Field (Get (Combined, 1), "entry_key"))
                         else String_Field (Current, "page_id")),
                        Natural_Field (Current, "generation") + 1,
                        Next_ID,
                        Combined);
                     Encoded : constant String := Write (Candidate);
                  begin
                     if Length (Combined) <=
                         Stabbypossum_Local_Delivery_Helpers.Max_Items_Per_Page
                       and then Encoded'Length <=
                         Stabbypossum_Local_Delivery_Helpers.Max_Page_Bytes
                     then
                        Status :=
                          (if Save_Page
                             (Target, To_String (Current_Path), Candidate, True)
                           then Mutation_Applied else Timeline_IO_Error);
                        return;
                     end if;

                     if Is_Head
                       and then Key > String_Field (Current, "newest_key")
                     then
                        if not Ensure_Archive (Target, Current) then
                           Status := Timeline_IO_Error;
                           return;
                        end if;
                        declare
                           New_Items : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
                           New_Head  : Stabbypossum_JSON.Value;
                        begin
                           Append (New_Items, Item);
                           New_Head := Make_Page
                             (Target,
                              Key,
                              1,
                              String_Field (Current, "page_id"),
                              New_Items);
                           Status :=
                             (if Save_Page
                                (Target, Head_Path (Target), New_Head, True)
                              then Mutation_Applied else Timeline_IO_Error);
                           return;
                        end;
                     end if;

                     declare
                        Split_At   : constant Positive :=
                          Positive (Length (Combined) / 2);
                        Upper      : constant Stabbypossum_JSON.Value :=
                          Slice (Combined, 1, Split_At);
                        Lower      : constant Stabbypossum_JSON.Value :=
                          Slice (Combined, Split_At + 1, Length (Combined));
                        Lower_ID   : constant String :=
                          String_Field (Get (Lower, 1), "entry_key");
                        Lower_Page : constant Stabbypossum_JSON.Value := Make_Page
                          (Target, Lower_ID, 1, Next_ID, Lower);
                        Upper_Page : constant Stabbypossum_JSON.Value := Make_Page
                          (Target,
                           String_Field (Current, "page_id"),
                           Natural_Field (Current, "generation") + 1,
                           Lower_ID,
                           Upper);
                     begin
                        if not Ensure_Archive (Target, Lower_Page)
                          or else not Save_Page
                            (Target,
                             To_String (Current_Path),
                             Upper_Page,
                             True)
                        then
                           Status := Timeline_IO_Error;
                        else
                           Status := Mutation_Applied;
                        end if;
                        return;
                     end;
                  end;
               elsif Next_ID = "" then
                  Status := Timeline_Corrupt;
                  return;
               else
                  Current_Path := To_Unbounded_String
                    (Page_Path (Target, Next_ID));
                  declare
                     Load : Load_Status;
                  begin
                     Load_Page_File
                       (Target,
                        To_String (Current_Path),
                        Next_ID,
                        Current,
                        Load);
                     if Load /= Load_OK then
                        Status :=
                          (if Load = Load_IO_Error
                           then Timeline_IO_Error else Timeline_Corrupt);
                        return;
                     end if;
                  end;
                  Is_Head := False;
               end if;
            end;
         end loop;
      end;
      Status := Timeline_Corrupt;
   exception
      when others =>
         Status := Timeline_IO_Error;
   end Store_New_Entry;

   function Target_Meta_JSON
     (Value : Stabbypossum_Local_Delivery_State.Target_Metadata)
      return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Result, "generation", Value.Generation);
      Stabbypossum_JSON.Set_Field (Result, "journal_count", Value.Journal_Count);
      Stabbypossum_JSON.Set_Field (Result, "live_count", Value.Live_Count);
      Stabbypossum_JSON.Set_Field (Result, "high_water", To_String (Value.High_Water));
      return Result;
   end Target_Meta_JSON;

   function Decode_Target_Meta
     (Value  : Stabbypossum_JSON.Value;
      Result : out Stabbypossum_Local_Delivery_State.Target_Metadata)
      return Boolean
   is
   begin
      Result := (others => <>);
      if Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.Object_Value
        or else Field_Count (Value) /= 4
        or else not Stabbypossum_JSON.Has_Field (Value, "generation")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "generation")) /=
          Stabbypossum_JSON.Integer_Value
        or else not Stabbypossum_JSON.Has_Field (Value, "journal_count")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "journal_count")) /=
          Stabbypossum_JSON.Integer_Value
        or else not Stabbypossum_JSON.Has_Field (Value, "live_count")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "live_count")) /=
          Stabbypossum_JSON.Integer_Value
        or else not Stabbypossum_JSON.Has_Field (Value, "high_water")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "high_water")) /=
          Stabbypossum_JSON.String_Value
      then
         return False;
      end if;
      Result.Generation := Natural_Field (Value, "generation");
      Result.Journal_Count := Natural_Field (Value, "journal_count");
      Result.Live_Count := Natural_Field (Value, "live_count");
      Result.High_Water := To_Unbounded_String
        (String_Field (Value, "high_water"));
      Result.Valid := Length (Result.High_Water) = 0
        or else Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
          (To_String (Result.High_Water));
      return Result.Valid;
   exception
      when others =>
         Result := (others => <>);
         return False;
   end Decode_Target_Meta;

   function Same_Target_Meta
     (Left, Right : Stabbypossum_Local_Delivery_State.Target_Metadata)
      return Boolean
   is
     (Left.Valid and then Right.Valid
      and then Left.Generation = Right.Generation
      and then Left.Journal_Count = Right.Journal_Count
      and then Left.Live_Count = Right.Live_Count
      and then Left.High_Water = Right.High_Water);

   function Make_Pending
     (Target       : Delivery_Target;
      State_Record : Stabbypossum_JSON.Value;
      Before_Meta  : Stabbypossum_Local_Delivery_State.Target_Metadata;
      After_Meta   : Stabbypossum_Local_Delivery_State.Target_Metadata)
      return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Result, "schema", Integer'(1));
      Stabbypossum_JSON.Set_Field (Result, "timeline", Timeline_Name (Target.Timeline));
      Stabbypossum_JSON.Set_Field (Result, "owner", To_String (Target.Owner));
      Stabbypossum_JSON.Set_Field (Result, "state_record", State_Record);
      Stabbypossum_JSON.Set_Field (Result, "meta_before", Target_Meta_JSON (Before_Meta));
      Stabbypossum_JSON.Set_Field (Result, "meta_after", Target_Meta_JSON (After_Meta));
      return Result;
   end Make_Pending;

   function Pending_Field_Set_Valid (Value : Stabbypossum_JSON.Value) return Boolean is
      Valid : Boolean := True;

      procedure Check_Field (Name : String; Item : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Item);
      begin
         if Name not in
           "schema" | "timeline" | "owner" | "state_record" |
           "meta_before" | "meta_after"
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
   end Pending_Field_Set_Valid;

   function Decode_Pending
     (Target       : Delivery_Target;
      Value        : Stabbypossum_JSON.Value;
      Mutation     : out Timeline_Mutation;
      State_Record : out Stabbypossum_JSON.Value;
      Before_Meta  : out Stabbypossum_Local_Delivery_State.Target_Metadata;
      After_Meta   : out Stabbypossum_Local_Delivery_State.Target_Metadata)
      return Boolean
   is
      Decode : Decode_Status;
   begin
      Mutation := Null_Mutation;
      State_Record := Stabbypossum_JSON.Create_Null;
      Before_Meta := (others => <>);
      After_Meta := (others => <>);
      if not Pending_Field_Set_Valid (Value)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "schema"))
          /= Stabbypossum_JSON.Integer_Value
        or else Natural_Field (Value, "schema") /= 1
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "timeline"))
          /= Stabbypossum_JSON.String_Value
        or else String_Field (Value, "timeline") /=
          Timeline_Name (Target.Timeline)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "owner"))
          /= Stabbypossum_JSON.String_Value
        or else String_Field (Value, "owner") /= To_String (Target.Owner)
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "state_record")) /=
          Stabbypossum_JSON.Object_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "meta_before")) /=
          Stabbypossum_JSON.Object_Value
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "meta_after")) /=
          Stabbypossum_JSON.Object_Value
      then
         return False;
      end if;
      State_Record := Stabbypossum_JSON.Field (Value, "state_record");
      if not Stabbypossum_JSON.Has_Field (State_Record, "mutation")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State_Record, "mutation")) /=
          Stabbypossum_JSON.Object_Value
        or else not Decode_Target_Meta (Stabbypossum_JSON.Field (Value, "meta_before"), Before_Meta)
        or else not Decode_Target_Meta (Stabbypossum_JSON.Field (Value, "meta_after"), After_Meta)
      then
         return False;
      end if;
      Decode_Journal_Record
        (Target, Stabbypossum_JSON.Field (State_Record, "mutation"), Mutation, Decode);
      return Decode = Decode_OK
        and then Before_Meta.Generation < Natural'Last
        and then After_Meta.Generation = Before_Meta.Generation + 1
        and then Before_Meta.Journal_Count < Natural'Last
        and then After_Meta.Journal_Count = Before_Meta.Journal_Count + 1;
   exception
      when others =>
         Mutation := Null_Mutation;
         State_Record := Stabbypossum_JSON.Create_Null;
         Before_Meta := (others => <>);
         After_Meta := (others => <>);
         return False;
   end Decode_Pending;

   procedure Apply_Internal
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Allow_View_Repair : Boolean;
      Recovery_Depth : Natural;
      Status   : out Apply_Status)
   is
      Gate       : constant Gate_Index := Gate_For (Target);
      Locked     : Boolean := False;
      Head       : Stabbypossum_JSON.Value;
      Head_State : Load_Status;
      Pending    : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Pending_Mutation : Timeline_Mutation := Null_Mutation;
      State_Record : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Before_Meta : Stabbypossum_Local_Delivery_State.Target_Metadata;
      After_Meta  : Stabbypossum_Local_Delivery_State.Target_Metadata;
      Current_Meta : Stabbypossum_Local_Delivery_State.Target_Metadata;
      Durable_Entry : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      Prepared_Metadata : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      State_Read  : Stabbypossum_Local_Delivery_State.Read_Status;
      State_Write : Stabbypossum_Local_Delivery_State.Write_Status;
      Has_Pending : Boolean := False;
      Had_Existing : Boolean := False;
      Repair_View : Boolean := False;
      Is_Delta : constant Boolean := Mutation.Counter_Kind /= No_Counter;
      Counter_Before : Natural := 0;
      Counter_After : Natural := 0;
      Counter_Changed : Boolean := False;
      --  A delta keeps the source revision of the entry it edits; the
      --  durable record written below carries it instead of the empty
      --  revision the delta was published with.
      Effective_Revision : Unbounded_String := Null_Unbounded_String;

      --  A delta for an entry that has left the pages edits nothing, but
      --  its durable record still has to name the entry's own revision:
      --  the delta's empty one makes a record that cannot be written.  A
      --  resumed intent has not read the entry yet, so it is read here.
      procedure Keep_Durable_Revision is
         Read_State : Stabbypossum_Local_Delivery_State.Read_Status;
      begin
         if not Durable_Entry.Valid then
            Stabbypossum_Local_Delivery_State.Lookup
              (State_Target (Target),
               To_String (Mutation.Entry_ID), To_String (Mutation.Object_ID),
               Durable_Entry, Read_State);
         end if;
         Effective_Revision := Durable_Entry.Revision;
      end Keep_Durable_Revision;
   begin
      if not Is_Valid (Target) then
         Status := Apply_Invalid_Target;
         return;
      elsif not Mutation.Valid
        or else Mutation.Target_Timeline /= Target.Timeline
        or else Mutation.Target_Owner /= Target.Owner
      then
         Status := Apply_Invalid_Mutation;
         return;
      end if;

      Timeline_Gates (Gate).Lock;
      Locked := True;
      Stabbypossum_Local_Delivery_State.Read_Pending
        (State_Target (Target), Pending, State_Read);
      if State_Read = Stabbypossum_Local_Delivery_State.State_Found then
         Has_Pending := True;
         if not Decode_Pending
           (Target, Pending, Pending_Mutation, State_Record,
            Before_Meta, After_Meta)
         then
            Status := Journal_Corrupt;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         elsif String'
           (Write (Make_Journal_Record (Target, Pending_Mutation))) /=
           String'(Write (Make_Journal_Record (Target, Mutation)))
         then
            if Recovery_Depth > 0 then
               --  Another caller may publish a fresh target intent between
               --  our unlock and retry.  Stop with a retryable result rather
               --  than growing the call stack under sustained contention.
               Status := Journal_IO_Error;
               Timeline_Gates (Gate).Unlock;
               Locked := False;
               return;
            end if;
            --  A crash may leave mutation A pending while the caller already
            --  presents B.  Reconcile A first, outside the non-reentrant
            --  target gate, then retry B.  Recovery_Depth bounds this to one
            --  recovery step even if another local-delivery task contends.
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            declare
               Resume_Status : Apply_Status;
            begin
               Apply_Internal
                 (Target, Pending_Mutation, Allow_View_Repair,
                  Recovery_Depth + 1, Resume_Status);
               if Resume_Status in Mutation_Applied | Mutation_Replayed then
                  Apply_Internal
                    (Target, Mutation, Allow_View_Repair,
                     Recovery_Depth + 1, Status);
               else
                  Status := Resume_Status;
               end if;
            end;
            return;
         end if;
         Prepared_Metadata := State_Metadata
           (Pending_Mutation,
            Accounting_Generation => After_Meta.Generation,
            Journal_Count_After   => After_Meta.Journal_Count,
            Live_Count_After      => After_Meta.Live_Count,
            High_Water_After      => To_String (After_Meta.High_Water));
      elsif State_Read /= Stabbypossum_Local_Delivery_State.State_Missing then
         Status :=
           (if State_Read = Stabbypossum_Local_Delivery_State.State_Invalid
            then Journal_Corrupt else Journal_IO_Error);
         Timeline_Gates (Gate).Unlock;
         Locked := False;
         return;
      end if;
      if Is_Delta and then not Has_Pending then
         --  A delta edits an entry already materialized here.  Without a
         --  live entry there is nothing to merge: acknowledge without
         --  journaling, so a delta can neither resurrect a tombstone nor
         --  create a bare item.
         Stabbypossum_Local_Delivery_State.Lookup
           (State_Target (Target),
            To_String (Mutation.Entry_ID), To_String (Mutation.Object_ID),
            Durable_Entry, State_Read);
         if State_Read = Stabbypossum_Local_Delivery_State.State_Missing
           or else
             (State_Read = Stabbypossum_Local_Delivery_State.State_Found
              and then Durable_Entry.Operation = Delete_Operation)
         then
            Log_Counter
              (Target, Mutation, "counter-skipped",
               (if State_Read = Stabbypossum_Local_Delivery_State.State_Missing
                then "entry-absent" else "entry-deleted"),
               0, 0);
            Status := Mutation_Stale;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         elsif State_Read /= Stabbypossum_Local_Delivery_State.State_Found then
            Status :=
              (if State_Read = Stabbypossum_Local_Delivery_State.State_Invalid
               then Journal_Corrupt else Journal_IO_Error);
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         end if;
      end if;
      declare
         Journal_Status : Journal_Publish_Status;
      begin
         Publish_Journal (Target, Mutation, Journal_Status);
         if Journal_Status = Journal_Publish_Not_Recovered then
            Status := Journal_Not_Recovered;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         elsif Journal_Status = Journal_Publish_Conflict then
            Status := Mutation_Conflict;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         elsif Journal_Status = Journal_Publish_Stale
           and then not Allow_View_Repair
         then
            Status := Mutation_Stale;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         elsif Journal_Status = Journal_Publish_IO_Error then
            Status := Journal_IO_Error;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         end if;
      end;
      if not Has_Pending then
         Stabbypossum_Local_Delivery_State.Lookup
           (State_Target (Target),
            To_String (Mutation.Entry_ID), To_String (Mutation.Object_ID),
            Durable_Entry, State_Read);
         if State_Read = Stabbypossum_Local_Delivery_State.State_Found then
            Had_Existing := True;
            declare
               Decision : constant
                 Stabbypossum_Local_Delivery_Helpers.Mutation_Decision :=
                   Stabbypossum_Local_Delivery_Helpers.Decide_Mutation
                     (Existing           => True,
                      Existing_Operation => Durable_Entry.Operation,
                      Existing_Key       =>
                        To_String (Durable_Entry.Mutation_Key),
                      Existing_Revision  =>
                        To_String (Durable_Entry.Revision),
                      Incoming_Operation => Mutation.Operation,
                      Incoming_Key       => To_String (Mutation.Mutation_Key),
                      Incoming_Revision  =>
                        (if Is_Delta
                         then To_String (Durable_Entry.Revision)
                         else To_String (Mutation.Revision)));
            begin
               case Decision is
                  when Stabbypossum_Local_Delivery_Helpers.Acknowledge_Replay =>
                     if Allow_View_Repair then
                        --  The durable point record is already current, but a
                        --  bounded journal replay may be rebuilding a lost
                        --  materialized page chain.  Reapply only the exact
                        --  latest mutation to the view; accounting remains
                        --  unchanged below.
                        Repair_View := True;
                     else
                        Status := Mutation_Replayed;
                        Timeline_Gates (Gate).Unlock;
                        Locked := False;
                        return;
                     end if;
                  when Stabbypossum_Local_Delivery_Helpers.Acknowledge_Stale =>
                     if Allow_View_Repair then
                        --  Rebuild in durable journal order, including the
                        --  superseded versions which establish an old-page
                        --  position before the latest Update/Delete arrives.
                        --  The point record remains authoritative and is not
                        --  rewritten by this page-only repair.
                        Repair_View := True;
                     else
                        Status := Mutation_Stale;
                        Timeline_Gates (Gate).Unlock;
                        Locked := False;
                        return;
                     end if;
                  when Stabbypossum_Local_Delivery_Helpers.Reject_Conflict =>
                     Status := Mutation_Conflict;
                     Timeline_Gates (Gate).Unlock;
                     Locked := False;
                     return;
                  when Stabbypossum_Local_Delivery_Helpers.Apply_Mutation =>
                     null;
               end case;
            end;
         elsif State_Read = Stabbypossum_Local_Delivery_State.State_Invalid then
            Status := Journal_Corrupt;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         elsif State_Read /= Stabbypossum_Local_Delivery_State.State_Missing then
            Status := Journal_IO_Error;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         end if;

         if not Repair_View then
            Stabbypossum_Local_Delivery_State.Read_Target_Metadata
              (State_Target (Target), Before_Meta, State_Read);
            if State_Read /= Stabbypossum_Local_Delivery_State.State_Found
              or else Before_Meta.Generation = Natural'Last
              or else Before_Meta.Journal_Count = Natural'Last
            then
               Status :=
                 (if State_Read = Stabbypossum_Local_Delivery_State.State_Invalid
                  then Journal_Corrupt else Journal_IO_Error);
               Timeline_Gates (Gate).Unlock;
               Locked := False;
               return;
            end if;
            declare
               Accounting : constant
                 Stabbypossum_Local_Delivery_State_Helpers.Accounting_Decision :=
                   Stabbypossum_Local_Delivery_State_Helpers.Decide_Accounting
                     (Existing           =>
                        Had_Existing and then Durable_Entry.Valid,
                      Existing_Operation => Durable_Entry.Operation,
                      Incoming_Operation => Mutation.Operation,
                      Live_Count         => Before_Meta.Live_Count);
            begin
               if Accounting = Stabbypossum_Local_Delivery_State_Helpers
                 .Accounting_Invalid
               then
                  Status := Journal_Corrupt;
                  Timeline_Gates (Gate).Unlock;
                  Locked := False;
                  return;
               end if;
               After_Meta :=
                 (Generation => Before_Meta.Generation + 1,
                  Journal_Count => Before_Meta.Journal_Count + 1,
                  Live_Count =>
                    Stabbypossum_Local_Delivery_State_Helpers.Count_After
                      (Before_Meta.Live_Count, Accounting),
                  High_Water => Before_Meta.High_Water,
                  Valid => True);
            end;
            if Length (After_Meta.High_Water) = 0
              or else Stabbypossum_Local_Delivery_Helpers.Order_Key_Is_Later
                (To_String (Mutation.Entry_Key),
                 To_String (After_Meta.High_Water))
            then
               After_Meta.High_Water := Mutation.Entry_Key;
            end if;
            State_Record := Make_State_Record
              (Target, Mutation,
               Accounting_Generation => After_Meta.Generation,
               Journal_Count_After   => After_Meta.Journal_Count,
               Live_Count_After      => After_Meta.Live_Count,
               High_Water_After      => To_String (After_Meta.High_Water));
            Prepared_Metadata := State_Metadata
              (Mutation,
               Accounting_Generation => After_Meta.Generation,
               Journal_Count_After   => After_Meta.Journal_Count,
               Live_Count_After      => After_Meta.Live_Count,
               High_Water_After      => To_String (After_Meta.High_Water));
            Stabbypossum_Local_Delivery_State.Write_Pending
              (State_Target (Target),
               Make_Pending
                 (Target, State_Record, Before_Meta, After_Meta),
               State_Write);
            if State_Write /= Stabbypossum_Local_Delivery_State.State_Written then
               Status :=
                 (if State_Write in
                    Stabbypossum_Local_Delivery_State.State_Write_Invalid |
                    Stabbypossum_Local_Delivery_State.State_Write_Conflict
                  then Journal_Corrupt else Journal_IO_Error);
               Timeline_Gates (Gate).Unlock;
               Locked := False;
               return;
            end if;
         end if;
      else
         Stabbypossum_Local_Delivery_State.Read_Target_Metadata
           (State_Target (Target), Current_Meta, State_Read);
         if State_Read /= Stabbypossum_Local_Delivery_State.State_Found then
            Status :=
              (if State_Read = Stabbypossum_Local_Delivery_State.State_Invalid
               then Journal_Corrupt else Journal_IO_Error);
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         elsif not Same_Target_Meta (Current_Meta, Before_Meta)
           and then not Same_Target_Meta (Current_Meta, After_Meta)
         then
            Status := Journal_Corrupt;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         end if;
      end if;
      Load_Page_File
        (Target, Head_Path (Target), "", Head, Head_State);
      if Head_State = Load_IO_Error then
         Status := Timeline_IO_Error;
      elsif Head_State = Load_Invalid then
         Status := Timeline_Corrupt;
      elsif Head_State = Load_Missing then
         if Is_Delta then
            --  The entry has left the timeline: its counter left with it.
            Counter_Changed := False;
            Keep_Durable_Revision;
            Log_Counter
              (Target, Mutation, "counter-dropped", "entry-not-in-pages",
               0, 0, Warn => True);
            Status := Mutation_Applied;
         else
            Store_New_Entry (Target, Mutation, Head, True, Status);
         end if;
      else
         declare
            Current      : Stabbypossum_JSON.Value := Head;
            Current_Path : Unbounded_String :=
              To_Unbounded_String (Head_Path (Target));
            Found        : Boolean := False;
            Reached_End  : Boolean := False;
         begin
            for Hop in 1 .. Maximum_Page_Hops loop
               declare
                  Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Current, "items");
               begin
                  for Index in 1 .. Length (Items) loop
                     declare
                        Existing : constant Stabbypossum_JSON.Value := Get (Items, Index);
                     begin
                        if String_Field (Existing, "entry_id") =
                          To_String (Mutation.Entry_ID)
                        then
                           Found := True;
                           if String_Field (Existing, "entry_key") /=
                               To_String (Mutation.Entry_Key)
                             or else String_Field (Existing, "object_id") /=
                               To_String (Mutation.Object_ID)
                           then
                              Status := Mutation_Conflict;
                           else
                              Effective_Revision :=
                                To_Unbounded_String (Source_Revision (Existing));
                              declare
                                 Existing_Operation : constant Mutation_Operation :=
                                   (if Boolean_Field (Existing, "deleted")
                                    then Delete_Operation else Upsert_Operation);
                                 Decision : constant
                                   Stabbypossum_Local_Delivery_Helpers.Mutation_Decision :=
                                     Stabbypossum_Local_Delivery_Helpers.Decide_Mutation
                                       (Existing           => True,
                                        Existing_Operation => Existing_Operation,
                                        Existing_Key       =>
                                          String_Field (Existing, "mutation_key"),
                                        Existing_Revision  =>
                                          Source_Revision (Existing),
                                        Incoming_Operation => Mutation.Operation,
                                        Incoming_Key       =>
                                          To_String (Mutation.Mutation_Key),
                                        Incoming_Revision  =>
                                          (if Is_Delta
                                           then Source_Revision (Existing)
                                           else To_String (Mutation.Revision)));
                              begin
                                 case Decision is
                                    when Stabbypossum_Local_Delivery_Helpers.Acknowledge_Replay =>
                                       Status := Mutation_Replayed;
                                    when Stabbypossum_Local_Delivery_Helpers.Acknowledge_Stale =>
                                       Status := Mutation_Stale;
                                    when Stabbypossum_Local_Delivery_Helpers.Reject_Conflict =>
                                       Status := Mutation_Conflict;
                                    when Stabbypossum_Local_Delivery_Helpers.Apply_Mutation =>
                                       declare
                                          Replacement : constant Stabbypossum_JSON.Value :=
                                            Merged_Item
                                              (Existing, Mutation,
                                               Counter_Before, Counter_After,
                                               Counter_Changed);
                                          New_Items : constant Stabbypossum_JSON.Value :=
                                            Replaced_With
                                              (Items,
                                               To_String (Mutation.Entry_ID),
                                               Replacement);
                                          New_Page : constant Stabbypossum_JSON.Value := Make_Page
                                            (Target,
                                             String_Field (Current, "page_id"),
                                             Natural_Field (Current, "generation") + 1,
                                             String_Field (Current, "next_page"),
                                             New_Items);
                                          --  The rewritten page is serialized
                                          --  once: this text is both the size
                                          --  check and what Save_Page writes.
                                          Encoded : constant String :=
                                            Write (New_Page);
                                       begin
                                          if Is_Delta and then not Counter_Changed then
                                             --  Member already present or
                                             --  absent: nothing to write.
                                             Status := Mutation_Applied;
                                          elsif Encoded'Length >
                                              Stabbypossum_Local_Delivery_Helpers
                                                .Max_Page_Bytes
                                          then
                                             --  Schema 1 keeps a stable item
                                             --  on its existing page.  An
                                             --  otherwise valid replacement
                                             --  that cannot fit is terminal,
                                             --  not a transient storage
                                             --  failure to retry forever.
                                             if Is_Delta then
                                                Counter_Changed := False;
                                                Log_Counter
                                                  (Target, Mutation,
                                                   "counter-dropped",
                                                   "page-full",
                                                   Counter_Before,
                                                   Counter_Before,
                                                   Warn => True);
                                                Status := Mutation_Applied;
                                             else
                                                Status := Apply_Invalid_Mutation;
                                             end if;
                                          else
                                             Status :=
                                               (if Save_Page
                                                  (Target,
                                                   To_String (Current_Path),
                                                   New_Page,
                                                   Encoded,
                                                   True)
                                                then Mutation_Applied
                                                else Timeline_IO_Error);
                                          end if;
                                       end;
                                 end case;
                              end;
                           end if;
                           exit;
                        elsif String_Field (Existing, "entry_key") =
                          To_String (Mutation.Entry_Key)
                        then
                           --  One stable position cannot identify two logical
                           --  entries, even if a producer accidentally reused
                           --  the same microsecond/sequence reservation.
                           Found := True;
                           Status := Mutation_Conflict;
                           exit;
                        end if;
                     end;
                  end loop;

                  exit when Found;
                  declare
                     Next_ID : constant String :=
                       String_Field (Current, "next_page");
                     Load : Load_Status;
                  begin
                     if Next_ID = "" then
                        Reached_End := True;
                        exit;
                     end if;
                     Current_Path := To_Unbounded_String
                       (Page_Path (Target, Next_ID));
                     Load_Page_File
                       (Target,
                        To_String (Current_Path),
                        Next_ID,
                        Current,
                        Load);
                     if Load /= Load_OK then
                        Status :=
                          (if Load = Load_IO_Error
                           then Timeline_IO_Error else Timeline_Corrupt);
                        Found := True;
                     end if;
                  end;
                  exit when Found;
               end;
            end loop;

            if not Found and then not Reached_End then
               Status := Timeline_Corrupt;
            elsif not Found and then Is_Delta then
               Counter_Changed := False;
               Keep_Durable_Revision;
               Log_Counter
                 (Target, Mutation, "counter-dropped", "entry-not-in-pages",
                  0, 0, Warn => True);
               Status := Mutation_Applied;
            elsif not Found then
               Store_New_Entry (Target, Mutation, Head, False, Status);
            end if;
         end;
      end if;

      if Is_Delta and then Status = Mutation_Applied
        and then Counter_Changed
      then
         Log_Counter
           (Target, Mutation, "counter-applied",
            Stabbypossum_Local_Delivery_Helpers.Counter_Name
              (Mutation.Counter_Kind),
            Counter_Before, Counter_After);
      end if;

      if Status in Mutation_Applied | Mutation_Replayed
        and then not Repair_View
      then
         if Is_Delta then
            declare
               Recorded : Stabbypossum_JSON.Value :=
                 Stabbypossum_JSON.Field (State_Record, "mutation");
            begin
               Stabbypossum_JSON.Set_Field
                 (Recorded, "revision", To_String (Effective_Revision));
               Stabbypossum_JSON.Set_Field (State_Record, "mutation", Recorded);
               Prepared_Metadata.Revision := Effective_Revision;
            end;
         end if;
         Stabbypossum_Local_Delivery_State.Write_Record
           (State_Target (Target), State_Record, Prepared_Metadata,
            State_Write);
         if State_Write not in
           Stabbypossum_Local_Delivery_State.State_Written |
           Stabbypossum_Local_Delivery_State.State_Already_Current
         then
            Status :=
              (if State_Write = Stabbypossum_Local_Delivery_State
                 .State_Write_Conflict
               then Journal_Corrupt else Journal_IO_Error);
         else
            Stabbypossum_Local_Delivery_State.Write_Target_Metadata
              (State_Target (Target), After_Meta, State_Write);
            if State_Write /= Stabbypossum_Local_Delivery_State.State_Written then
               Status := Journal_IO_Error;
            else
               Stabbypossum_Local_Delivery_State.Clear_Pending
                 (State_Target (Target), State_Write);
               if State_Write not in
                 Stabbypossum_Local_Delivery_State.State_Written |
                 Stabbypossum_Local_Delivery_State.State_Already_Current
               then
                  Status := Journal_IO_Error;
               end if;
            end if;
         end if;
      end if;

      Timeline_Gates (Gate).Unlock;
      Locked := False;
   exception
      when Error : others =>
         if Locked then
            Timeline_Gates (Gate).Unlock;
         end if;
         Status := Timeline_IO_Error;
         Stabbypossum_Log.Error_XULF
           (Context => "local.delivery",
            Event   => "apply-failed",
            Reason  => "exception",
            File    => "src/storage/stabbypossum_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-06a803d7-c2b7-4a18-aa3c-a2b8e1766195",
            Extra   =>
              Stabbypossum_Log.Field
                ("timeline", Timeline_Name (Target.Timeline))
              & Stabbypossum_Log.Field ("owner", To_String (Target.Owner))
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "timeline,owner,exception,retry");
   end Apply_Internal;

   procedure Apply
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Status   : out Apply_Status)
   is
   begin
      Apply_Internal
        (Target, Mutation, Allow_View_Repair => False,
         Recovery_Depth => 0, Status => Status);
   end Apply;

   procedure Resume_Pending
     (Target : Delivery_Target;
      Status : out Apply_Status)
   is
      Gate : constant Gate_Index := Gate_For (Target);
      Locked : Boolean := False;
      Pending, State_Record : Stabbypossum_JSON.Value;
      Mutation : Timeline_Mutation;
      Before_Meta, After_Meta : Stabbypossum_Local_Delivery_State.Target_Metadata;
      Read_Status : Stabbypossum_Local_Delivery_State.Read_Status;
   begin
      Status := Apply_Invalid_Target;
      if not Is_Valid (Target) then
         return;
      end if;
      Timeline_Gates (Gate).Lock;
      Locked := True;
      Stabbypossum_Local_Delivery_State.Read_Pending
        (State_Target (Target), Pending, Read_Status);
      if Read_Status = Stabbypossum_Local_Delivery_State.State_Missing then
         Status := Mutation_Replayed;
      elsif Read_Status /= Stabbypossum_Local_Delivery_State.State_Found then
         Status := Journal_IO_Error;
      elsif not Decode_Pending
        (Target, Pending, Mutation, State_Record, Before_Meta, After_Meta)
      then
         Status := Journal_Corrupt;
      else
         Timeline_Gates (Gate).Unlock;
         Locked := False;
         Apply (Target, Mutation, Status);
         return;
      end if;
      Timeline_Gates (Gate).Unlock;
      Locked := False;
   exception
      when others =>
         if Locked then
            Timeline_Gates (Gate).Unlock;
         end if;
         Status := Journal_IO_Error;
   end Resume_Pending;

   procedure Read_Path
     (Target : Delivery_Target;
      Path   : String;
      Expected_Page_ID : String;
      Page   : out Stabbypossum_JSON.Value;
      Status : out Read_Status)
   is
      Load : Load_Status;
   begin
      if not Is_Valid (Target) then
         Page := Stabbypossum_JSON.Create_Null;
         Status := Read_Invalid_Target;
         return;
      end if;
      Load_Page_File (Target, Path, Expected_Page_ID, Page, Load);
      Status :=
        (case Load is
           when Load_OK       => Page_Read,
           when Load_Missing  => Page_Not_Found,
           when Load_Invalid  => Read_Corrupt,
           when Load_IO_Error => Read_IO_Error);
   end Read_Path;

   procedure Read_Head
     (Target : Delivery_Target;
      Page   : out Stabbypossum_JSON.Value;
      Status : out Read_Status)
   is
   begin
      if not Is_Valid (Target) then
         Page := Stabbypossum_JSON.Create_Null;
         Status := Read_Invalid_Target;
         return;
      end if;
      Read_Path (Target, Head_Path (Target), "", Page, Status);
   exception
      when others =>
         Page := Stabbypossum_JSON.Create_Null;
         Status := Read_IO_Error;
   end Read_Head;

   procedure Read_Page
     (Target  : Delivery_Target;
      Page_ID : String;
      Page    : out Stabbypossum_JSON.Value;
      Status  : out Read_Status)
   is
   begin
      if not Is_Valid (Target) then
         Page := Stabbypossum_JSON.Create_Null;
         Status := Read_Invalid_Target;
         return;
      elsif not Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key (Page_ID) then
         Page := Stabbypossum_JSON.Create_Null;
         Status := Read_Invalid_Page_ID;
         return;
      end if;
      Read_Path
        (Target, Page_Path (Target, Page_ID), Page_ID, Page, Status);
   exception
      when others =>
         Page := Stabbypossum_JSON.Create_Null;
         Status := Read_IO_Error;
   end Read_Page;

   function First_Cursor (Target : Delivery_Target) return Timeline_Cursor is
   begin
      if not Is_Valid (Target) then
         return Null_Cursor;
      end if;
      return
        (Target_Timeline => Target.Timeline,
         Target_Owner    => Target.Owner,
         Before_Key      => Null_Unbounded_String,
         Page_Hint       => Null_Unbounded_String,
         Valid           => True);
   end First_Cursor;

   procedure Decode_Cursor
     (Target : Delivery_Target;
      Secret : String;
      Wire   : String;
      Cursor : out Timeline_Cursor;
      Status : out Cursor_Status)
   is
      Separator : Natural := 0;
   begin
      Cursor := Null_Cursor;
      if not Is_Valid (Target) then
         Status := Cursor_Invalid_Target;
         return;
      elsif Secret = "" then
         Status := Cursor_Invalid_Secret;
         return;
      elsif Wire'Length not in 66 .. Max_Cursor_Wire_Bytes then
         Status := Cursor_Invalid_Wire;
         return;
      end if;

      for Index in Wire'Range loop
         if Wire (Index) = '.' then
            if Separator /= 0 then
               Status := Cursor_Invalid_Wire;
               return;
            end if;
            Separator := Index;
         end if;
      end loop;
      if Separator = 0
        or else Separator = Wire'First
        or else Wire'Last - Separator /= 64
      then
         Status := Cursor_Invalid_Wire;
         return;
      end if;

      declare
         Encoded   : constant String := Wire (Wire'First .. Separator - 1);
         Signature : constant String := Wire (Separator + 1 .. Wire'Last);
         Expected  : constant String := Sign_Cursor (Secret, Encoded);
         --  A cursor a client got from an older release, still paging.
         Expected_Before : constant String :=
           Sign_Cursor
             (Secret, Encoded,
              Stabbypossum_Legacy_Fields.Legacy (Cursor_Domain));
         Decoded_OK : Boolean;
      begin
         if not Stabbypossum_Local_Delivery_Helpers.Constant_Time_Equal
           (Signature, Expected)
           and then not Stabbypossum_Local_Delivery_Helpers.Constant_Time_Equal
             (Signature, Expected_Before)
         then
            Status := Cursor_Invalid_Wire;
            return;
         end if;

         declare
            Payload : constant String := Base64URL_Decode (Encoded, Decoded_OK);
         begin
            if not Decoded_OK or else Payload'Length > 1_024 then
               Status := Cursor_Invalid_Wire;
               return;
            end if;
            declare
               Scan : constant Stabbypossum_JSON_Lexical_Boundary.Scan_Report :=
                 Stabbypossum_JSON_Lexical_Boundary.Scan_Object
                   (Payload, Stabbypossum_JSON_Lexical_Boundary.Timeline_Page);
            begin
               if Scan.Status =
                 Stabbypossum_JSON_Lexical_Boundary.Scan_Internal_Error
               then
                  Status := Cursor_Operational_Error;
                  return;
               elsif Scan.Status /= Stabbypossum_JSON_Lexical_Boundary.Scan_OK then
                  Status := Cursor_Invalid_Wire;
                  return;
               end if;
            end;

            declare
               Value : constant Stabbypossum_JSON.Value := Read (Payload);
               Owner : Unbounded_String;
               Before : Unbounded_String;
               Hint : Unbounded_String;
            begin
               if not Cursor_Field_Set_Valid (Value)
                 or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "schema")) /=
                   Stabbypossum_JSON.Integer_Value
                 or else Natural_Field (Value, "schema") /= Schema
                 or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "timeline")) /=
                   Stabbypossum_JSON.String_Value
                 or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "owner")) /=
                   Stabbypossum_JSON.String_Value
                 or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "before_key")) /=
                   Stabbypossum_JSON.String_Value
                 or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "page_hint")) /=
                   Stabbypossum_JSON.String_Value
               then
                  Status := Cursor_Invalid_Wire;
                  return;
               end if;
               Owner := To_Unbounded_String (String_Field (Value, "owner"));
               Before :=
                 To_Unbounded_String (String_Field (Value, "before_key"));
               Hint :=
                 To_Unbounded_String (String_Field (Value, "page_hint"));
               if String_Field (Value, "timeline") /=
                    Timeline_Name (Target.Timeline)
                 or else Owner /= Target.Owner
                 or else not
                   Stabbypossum_Local_Delivery_Helpers.Valid_Cursor_Shape
                     (Target.Timeline,
                      To_String (Owner),
                      To_String (Before),
                      To_String (Hint))
               then
                  Status := Cursor_Invalid_Wire;
                  return;
               end if;
               Cursor :=
                 (Target_Timeline => Target.Timeline,
                  Target_Owner    => Owner,
                  Before_Key      => Before,
                  Page_Hint       => Hint,
                  Valid           => True);
               Status := Cursor_Ready;
            end;
         end;
      end;
   exception
      when Stabbypossum_JSON.Invalid_JSON =>
         Cursor := Null_Cursor;
         Status := Cursor_Invalid_Wire;
      when others =>
         Cursor := Null_Cursor;
         Status := Cursor_Operational_Error;
   end Decode_Cursor;

   procedure Encode_Cursor
     (Target : Delivery_Target;
      Secret : String;
      Cursor : Timeline_Cursor;
      Wire   : out Unbounded_String;
      Status : out Cursor_Status)
   is
   begin
      Wire := Null_Unbounded_String;
      if not Is_Valid (Target) then
         Status := Cursor_Invalid_Target;
         return;
      elsif Secret = "" then
         Status := Cursor_Invalid_Secret;
         return;
      elsif not Cursor.Valid
        or else Cursor.Target_Timeline /= Target.Timeline
        or else Cursor.Target_Owner /= Target.Owner
        or else not Stabbypossum_Local_Delivery_Helpers.Valid_Cursor_Shape
          (Cursor.Target_Timeline,
           To_String (Cursor.Target_Owner),
           To_String (Cursor.Before_Key),
           To_String (Cursor.Page_Hint))
      then
         Status := Cursor_Invalid_Wire;
         return;
      end if;

      declare
         Value : Stabbypossum_JSON.Value := Create_Object;
      begin
         Stabbypossum_JSON.Set_Field (Value, "schema", Schema);
         Stabbypossum_JSON.Set_Field (Value, "timeline", Timeline_Name (Cursor.Target_Timeline));
         Stabbypossum_JSON.Set_Field (Value, "owner", To_String (Cursor.Target_Owner));
         Stabbypossum_JSON.Set_Field (Value, "before_key", To_String (Cursor.Before_Key));
         Stabbypossum_JSON.Set_Field (Value, "page_hint", To_String (Cursor.Page_Hint));
         declare
            Payload : constant String := Write (Value);
            Encoded : constant String := Base64URL_Encode (Payload);
            Result  : constant String :=
              Encoded & "." & Sign_Cursor (Secret, Encoded);
         begin
            if Result'Length > Max_Cursor_Wire_Bytes then
               Status := Cursor_Operational_Error;
               return;
            end if;
            Wire := To_Unbounded_String (Result);
            Status := Cursor_Ready;
         end;
      end;
   exception
      when others =>
         Wire := Null_Unbounded_String;
         Status := Cursor_Operational_Error;
   end Encode_Cursor;

   function Watermark_Path (Target : Delivery_Target) return String is
     (Ada.Directories.Compose (Timeline_Root (Target), "watermark.json"));

   type Watermark_Load_Status is
     (Watermark_OK, Watermark_Missing, Watermark_Invalid, Watermark_IO_Error);

   procedure Load_Watermark
     (Target : Delivery_Target;
      Key    : out Unbounded_String;
      Status : out Watermark_Load_Status)
   is
      Raw         : Unbounded_String;
      Read_Result : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Key := Null_Unbounded_String;
      if Target.Timeline /= Notifications_Timeline then
         Status := Watermark_Missing;
         return;
      end if;
      Stabbypossum_FS.Read_Exact_File_Under
        (Root    => To_String (Target.Storage_Root),
         Path    => Watermark_Path (Target),
         Maximum => 256,
         Value   => Raw,
         Status  => Read_Result);
      case Read_Result is
         when Stabbypossum_FS.Read_Not_Found =>
            Status := Watermark_Missing;
            return;
         when Stabbypossum_FS.Read_Too_Large =>
            Status := Watermark_Invalid;
            return;
         when Stabbypossum_FS.Read_Failed =>
            Status := Watermark_IO_Error;
            return;
         when Stabbypossum_FS.Read_Succeeded =>
            null;
      end case;
      declare
         Scan : constant Stabbypossum_JSON_Lexical_Boundary.Scan_Report :=
           Stabbypossum_JSON_Lexical_Boundary.Scan_Object
             (To_String (Raw), Stabbypossum_JSON_Lexical_Boundary.Timeline_Page);
      begin
         if Scan.Status = Stabbypossum_JSON_Lexical_Boundary.Scan_Internal_Error
         then
            Status := Watermark_IO_Error;
            return;
         elsif Scan.Status /= Stabbypossum_JSON_Lexical_Boundary.Scan_OK then
            Status := Watermark_Invalid;
            return;
         end if;
      end;
      declare
         Value : constant Stabbypossum_JSON.Value :=
           Read (To_String (Raw));
      begin
         if Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.Object_Value
           or else Field_Count (Value) /= 2
           or else not Stabbypossum_JSON.Has_Field (Value, "schema")
           or else not Stabbypossum_JSON.Has_Field (Value, "cleared_through")
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "schema")) /=
             Stabbypossum_JSON.Integer_Value
           or else Natural_Field (Value, "schema") /= Schema
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "cleared_through")) /=
             Stabbypossum_JSON.String_Value
           or else not Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
             (String_Field (Value, "cleared_through"))
         then
            Status := Watermark_Invalid;
            return;
         end if;
         Key := To_Unbounded_String (String_Field (Value, "cleared_through"));
         Status := Watermark_OK;
      end;
   exception
      when Stabbypossum_JSON.Invalid_JSON =>
         Key := Null_Unbounded_String;
         Status := Watermark_Invalid;
      when others =>
         Key := Null_Unbounded_String;
         Status := Watermark_IO_Error;
   end Load_Watermark;

   procedure Read_Window
     (Target      : Delivery_Target;
      Cursor      : Timeline_Cursor;
      Limit       : Positive;
      Items       : out Stabbypossum_JSON.Value;
      Next_Cursor : out Timeline_Cursor;
      Has_More    : out Boolean;
      ETag        : out Unbounded_String;
      Generation  : out Natural;
      Status      : out Window_Status)
   is
      Current       : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Load          : Load_Status;
      Watermark     : Unbounded_String;
      Watermark_Load : Watermark_Load_Status;
      Before        : Unbounded_String;
      Last_Scanned  : Unbounded_String;
      Last_Page     : Unbounded_String;
      Next_ID       : Unbounded_String;
      ETag_Material : Unbounded_String;
      Pages_Read    : Natural := 0;
      Reached_End   : Boolean := False;

      procedure Fail (Result : Window_Status) is
      begin
         Items := Stabbypossum_JSON.Create_Array;
         Next_Cursor := Null_Cursor;
         Has_More := False;
         ETag := Null_Unbounded_String;
         Generation := 0;
         Status := Result;
      end Fail;

      procedure Load_Next (Page_ID : String; Success : out Boolean) is
      begin
         Load_Page_File
           (Target, Page_Path (Target, Page_ID), Page_ID, Current, Load);
         Success := Load = Load_OK;
         if Load = Load_Missing or else Load = Load_Invalid then
            Fail (Window_Corrupt);
         elsif Load = Load_IO_Error then
            Fail (Window_IO_Error);
         end if;
      end Load_Next;
   begin
      Items := Stabbypossum_JSON.Create_Array;
      Next_Cursor := Null_Cursor;
      Has_More := False;
      ETag := Null_Unbounded_String;
      Generation := 0;
      if not Is_Valid (Target) then
         Fail (Window_Invalid_Target);
         return;
      elsif not Cursor.Valid
        or else Cursor.Target_Timeline /= Target.Timeline
        or else Cursor.Target_Owner /= Target.Owner
        or else not Stabbypossum_Local_Delivery_Helpers.Valid_Cursor_Shape
          (Cursor.Target_Timeline,
           To_String (Cursor.Target_Owner),
           To_String (Cursor.Before_Key),
           To_String (Cursor.Page_Hint))
      then
         Fail (Window_Invalid_Cursor);
         return;
      elsif not Stabbypossum_Local_Delivery_Helpers.Valid_Window_Limit (Limit)
      then
         Fail (Window_Invalid_Limit);
         return;
      end if;

      Load_Watermark (Target, Watermark, Watermark_Load);
      if Watermark_Load = Watermark_Invalid then
         Fail (Window_Corrupt);
         return;
      elsif Watermark_Load = Watermark_IO_Error then
         Fail (Window_IO_Error);
         return;
      end if;
      Before := Cursor.Before_Key;
      ETag_Material := To_Unbounded_String
        (Timeline_Name (Target.Timeline) & ASCII.NUL &
         To_String (Target.Owner) & ASCII.NUL & To_String (Before) & ASCII.NUL &
         Positive'Image (Limit) & ASCII.NUL & To_String (Watermark));

      if To_String (Cursor.Page_Hint) /= "" then
         Load_Page_File
           (Target,
            Page_Path (Target, To_String (Cursor.Page_Hint)),
            To_String (Cursor.Page_Hint), Current, Load);
         if Load = Load_Missing then
            Load_Page_File
              (Target, Head_Path (Target), "", Current, Load);
         end if;
      else
         Load_Page_File (Target, Head_Path (Target), "", Current, Load);
      end if;
      case Load is
         when Load_Missing =>
            ETag := To_Unbounded_String
              ('"' & GNAT.SHA256.Digest (To_String (ETag_Material)) & '"');
            Status := Window_Empty;
            return;
         when Load_Invalid =>
            Fail (Window_Corrupt);
            return;
         when Load_IO_Error =>
            Fail (Window_IO_Error);
            return;
         when Load_OK =>
            null;
      end case;

      for Page_Number in 1 ..
        Stabbypossum_Local_Delivery_Helpers.Page_Read_Budget (Limit)
      loop
         Pages_Read := Pages_Read + 1;
         declare
            Page_ID : constant String := String_Field (Current, "page_id");
            Page_Generation : constant Natural :=
              Natural_Field (Current, "generation");
            Page_Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Current, "items");
            Page_Next : constant String := String_Field (Current, "next_page");
         begin
            Generation := Natural'Max (Generation, Page_Generation);
            Append
              (ETag_Material,
               ASCII.NUL & Page_ID & ":" & Natural'Image (Page_Generation));
            Next_ID := To_Unbounded_String (Page_Next);
            for Index in 1 .. Length (Page_Items) loop
               declare
                  Item : constant Stabbypossum_JSON.Value := Get (Page_Items, Index);
                  Key  : constant String := String_Field (Item, "entry_key");
               begin
                  if To_String (Before) = "" or else Key < To_String (Before)
                  then
                     Last_Scanned := To_Unbounded_String (Key);
                     Last_Page := To_Unbounded_String (Page_ID);
                     if not Boolean_Field (Item, "deleted")
                       and then
                         (To_String (Watermark) = ""
                          or else Key > To_String (Watermark))
                     then
                        Append (Items, Stabbypossum_JSON.Field (Item, "projection"));
                        if Length (Items) = Limit then
                           Has_More := Index < Length (Page_Items)
                             or else Page_Next /= "";
                           Reached_End := not Has_More;
                           exit;
                        end if;
                     end if;
                  end if;
               end;
            end loop;
            exit when Length (Items) = Limit;
            if Page_Next = "" then
               Reached_End := True;
               exit;
            elsif Page_Number =
              Stabbypossum_Local_Delivery_Helpers.Page_Read_Budget (Limit)
            then
               Has_More := True;
               exit;
            else
               declare
                  Loaded : Boolean;
               begin
                  Load_Next (Page_Next, Loaded);
                  if not Loaded then
                     return;
                  end if;
               end;
            end if;
         end;
      end loop;

      if not Reached_End and then not Has_More then
         Has_More := To_String (Next_ID) /= "";
      end if;
      if Has_More then
         Next_Cursor :=
           (Target_Timeline => Target.Timeline,
            Target_Owner    => Target.Owner,
            Before_Key      =>
              (if To_String (Last_Scanned) /= ""
               then Last_Scanned else Cursor.Before_Key),
            Page_Hint       =>
              (if To_String (Last_Page) /= ""
               then Last_Page else Next_ID),
            Valid           => True);
      end if;
      ETag := To_Unbounded_String
        ('"' & GNAT.SHA256.Digest (To_String (ETag_Material)) & '"');
      Status :=
        (if Length (Items) = 0 and then not Has_More
         then Window_Empty else Window_Read);
      Stabbypossum_Log.Debug_XULF
        (Context => "local.delivery.window",
         Event   => "read",
         Reason  => "materialized-window",
         File    => "src/storage/stabbypossum_local_delivery.adb",
         Line    => 1,
         Site    => "xulf-7d7d4e38-8eca-4b91-b3c1-96c1c6476512",
         Extra   =>
           Stabbypossum_Log.Field ("action", "read-window")
           & Stabbypossum_Log.Field ("timeline", Timeline_Name (Target.Timeline))
           & Stabbypossum_Log.Field ("owner", To_String (Target.Owner))
           & Stabbypossum_Log.Field ("limit", Limit)
           & Stabbypossum_Log.Field ("item-count", Length (Items))
           & Stabbypossum_Log.Field ("page-count", Pages_Read)
           & Stabbypossum_Log.Field ("has-more", Boolean'Image (Has_More))
           & Stabbypossum_Log.Field ("generation", Generation)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,timeline,owner,limit,item-count,page-count,has-more,"
           & "generation,retry");
   exception
      when others =>
         Fail (Window_IO_Error);
   end Read_Window;

   procedure Find_Notification
     (Target          : Delivery_Target;
      Notification_ID : String;
      Identity        : out Unbounded_String;
      Status          : out Window_Status)
   is
      Current : Stabbypossum_JSON.Value;
      Load    : Load_Status;
      --  A page chain that loops is corrupt, not endless.
      Pages   : Natural := 0;
      Max_Pages : constant := 100_000;
   begin
      Identity := Null_Unbounded_String;
      if not Is_Valid (Target)
        or else Target.Timeline /= Notifications_Timeline
      then
         Status := Window_Invalid_Target;
         return;
      end if;
      Load_Page_File (Target, Head_Path (Target), "", Current, Load);
      loop
         case Load is
            when Load_Missing =>
               Status := Window_Empty;
               return;
            when Load_Invalid =>
               Status := Window_Corrupt;
               return;
            when Load_IO_Error =>
               Status := Window_IO_Error;
               return;
            when Load_OK =>
               null;
         end case;
         declare
            Items : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Field (Current, "items");
            Next  : constant String := String_Field (Current, "next_page");
         begin
            for Index in 1 .. Length (Items) loop
               declare
                  Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
               begin
                  if not Boolean_Field (Item, "deleted")
                    and then String_Field
                      (Stabbypossum_JSON.Field (Item, "projection"), "id")
                      = Notification_ID
                  then
                     Identity := To_Unbounded_String
                       (String_Field (Item, "entry_id"));
                     Status := Window_Read;
                     return;
                  end if;
               end;
            end loop;
            if Next = "" then
               Status := Window_Empty;
               return;
            end if;
            Pages := Pages + 1;
            if Pages = Max_Pages then
               Status := Window_Corrupt;
               return;
            end if;
            Load_Page_File
              (Target, Page_Path (Target, Next), Next, Current, Load);
         end;
      end loop;
   exception
      when others =>
         Identity := Null_Unbounded_String;
         Status := Window_IO_Error;
   end Find_Notification;

   procedure Clear_Notifications
     (Target : Delivery_Target;
      Status : out Notification_Clear_Status)
   is
      Gate          : constant Gate_Index := Gate_For (Target);
      Locked        : Boolean := False;
      Head          : Stabbypossum_JSON.Value;
      Head_Load     : Load_Status;
      Existing      : Unbounded_String;
      Existing_Load : Watermark_Load_Status;
   begin
      if not Is_Valid (Target)
        or else Target.Timeline /= Notifications_Timeline
      then
         Status := Clear_Invalid_Target;
         return;
      end if;
      Timeline_Gates (Gate).Lock;
      Locked := True;
      Load_Page_File (Target, Head_Path (Target), "", Head, Head_Load);
      case Head_Load is
         when Load_Missing =>
            Status := Notifications_Empty;
         when Load_Invalid =>
            Status := Clear_Corrupt;
         when Load_IO_Error =>
            Status := Clear_IO_Error;
         when Load_OK =>
            Load_Watermark (Target, Existing, Existing_Load);
            if Existing_Load = Watermark_Invalid then
               Status := Clear_Corrupt;
            elsif Existing_Load = Watermark_IO_Error then
               Status := Clear_IO_Error;
            else
               declare
                  Through : constant String := String_Field (Head, "newest_key");
               begin
                  if Existing_Load = Watermark_OK
                    and then To_String (Existing) >= Through
                  then
                     Status := Notifications_Already_Clear;
                  else
                     declare
                        Value : Stabbypossum_JSON.Value := Create_Object;
                     begin
                        Stabbypossum_JSON.Set_Field (Value, "schema", Schema);
                        Stabbypossum_JSON.Set_Field (Value, "cleared_through", Through);
                        Status :=
                          (if Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                             (Root      => To_String (Target.Storage_Root),
                              Path      => Watermark_Path (Target),
                              Value     => Write (Value),
                              Overwrite => True)
                           then Notifications_Cleared else Clear_IO_Error);
                     end;
                  end if;
               end;
            end if;
      end case;
      Timeline_Gates (Gate).Unlock;
      Locked := False;
      Stabbypossum_Log.Debug_XULF
        (Context => "local.delivery.notifications",
         Event   => "clear",
         Reason  => "watermark-result",
         File    => "src/storage/stabbypossum_local_delivery.adb",
         Line    => 1,
         Site    => "xulf-9e088522-c0a9-42f5-aeb6-309dcd34b1bd",
         Extra   =>
           Stabbypossum_Log.Field ("action", "advance-watermark")
           & Stabbypossum_Log.Field ("timeline", "notifications")
           & Stabbypossum_Log.Field ("owner", To_String (Target.Owner))
           & Stabbypossum_Log.Field
             ("result", Notification_Clear_Status'Image (Status))
           & Stabbypossum_Log.Field
             ("retry", (if Status = Clear_IO_Error then "true" else "false")),
         Required_Fields => "action,timeline,owner,result,retry");
   exception
      when others =>
         if Locked then
            Timeline_Gates (Gate).Unlock;
         end if;
         Status := Clear_IO_Error;
   end Clear_Notifications;

   function First_Journal_Cursor
     (Target : Delivery_Target) return Journal_Cursor
   is
   begin
      if not Is_Valid (Target) then
         return Null_Journal_Cursor;
      end if;
      return
        (Target_Timeline => Target.Timeline,
         Target_Owner    => Target.Owner,
         After_Record    => Null_Unbounded_String,
         Valid           => True);
   end First_Journal_Cursor;

   --  Lookup cannot tell a damaged record from a sound one bound to another
   --  object than the caller named; asking again by entry alone can.
   function Is_Identity_Mismatch
     (Target    : Delivery_Target;
      Entry_ID  : String;
      Object_ID : String) return Boolean
   is
      Value : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      State : Stabbypossum_Local_Delivery_State.Read_Status;
      use type Stabbypossum_Local_Delivery_State.Read_Status;
   begin
      if Entry_ID = "" or else Object_ID = "" then
         return False;
      end if;
      Stabbypossum_Local_Delivery_State.Lookup
        (State_Target (Target), Entry_ID, "", Value, State);
      return State = Stabbypossum_Local_Delivery_State.State_Found
        and then To_String (Value.Object_ID) /= Object_ID;
   exception
      when others =>
         return False;
   end Is_Identity_Mismatch;

   procedure Find_Entry_Key
     (Target       : Delivery_Target;
      Entry_ID     : String;
      Object_ID    : String;
      Entry_Key    : out Unbounded_String;
      Bound_Object : out Unbounded_String;
      Status       : out Entry_Key_Lookup_Status)
   is
      Value : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      State : Stabbypossum_Local_Delivery_State.Read_Status;
      Active : Stabbypossum_Local_Delivery_State.Activation_Status;
   begin
      Entry_Key := Null_Unbounded_String;
      Bound_Object := Null_Unbounded_String;
      if not Is_Valid (Target) then
         Status := Entry_Key_Invalid_Target;
         return;
      elsif (Entry_ID = "" and then Object_ID = "")
        or else Entry_ID'Length >
          Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
        or else Object_ID'Length >
          Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
      then
         Status := Entry_Key_Invalid_Identity;
         return;
      end if;

      Stabbypossum_Local_Delivery_State.Activation (State_Target (Target), Active);
      if Active = Stabbypossum_Local_Delivery_State.State_Not_Active then
         Status := Entry_Key_Journal_Not_Recovered;
         return;
      elsif Active /= Stabbypossum_Local_Delivery_State.State_Active then
         Status := Entry_Key_Journal_IO_Error;
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Lookup
        (State_Target (Target), Entry_ID, Object_ID, Value, State);
      case State is
         when Stabbypossum_Local_Delivery_State.State_Invalid |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Status :=
              (if Is_Identity_Mismatch (Target, Entry_ID, Object_ID)
               then Entry_Key_Identity_Mismatch
               else Entry_Key_Journal_Corrupt);
         when Stabbypossum_Local_Delivery_State.State_IO_Error =>
            Status := Entry_Key_Journal_IO_Error;
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            Status := Entry_Key_Not_Found;
         when Stabbypossum_Local_Delivery_State.State_Found =>
            Entry_Key := Value.Entry_Key;
            Bound_Object := Value.Object_ID;
            Status := Entry_Key_Found;
      end case;
   exception
      when others =>
         Entry_Key := Null_Unbounded_String;
         Bound_Object := Null_Unbounded_String;
         Status := Entry_Key_Journal_IO_Error;
   end Find_Entry_Key;

   procedure Find_Entry_Key
     (Target    : Delivery_Target;
      Entry_ID  : String;
      Object_ID : String;
      Entry_Key : out Unbounded_String;
      Status    : out Entry_Key_Lookup_Status)
   is
      Bound_Object : Unbounded_String;
   begin
      Find_Entry_Key
        (Target, Entry_ID, Object_ID, Entry_Key, Bound_Object, Status);
   end Find_Entry_Key;

   procedure Reserve_Entry_Key
     (Target        : Delivery_Target;
      Entry_ID      : String;
      Object_ID     : String;
      Suggested_Key : String;
      Entry_Key     : out Unbounded_String;
      Status        : out Entry_Key_Reservation_Status)
   is
      Gate   : constant Gate_Index := Gate_For (Target);
      Locked : Boolean := False;

      procedure Load_Metadata
        (Path   : String;
         Value  : out Stabbypossum_JSON.Value;
         Result : out Reservation_Load_Status)
      is
         Raw : Unbounded_String;
         Read_Status : Stabbypossum_FS.Bounded_Read_Status;
      begin
         Value := Stabbypossum_JSON.Create_Null;
         Stabbypossum_FS.Read_Exact_File_Under
           (Root    => To_String (Target.Storage_Root),
            Path    => Path,
            Maximum => Stabbypossum_Local_Delivery_Helpers
              .Max_Journal_Record_Bytes,
            Value   => Raw,
            Status  => Read_Status);
         case Read_Status is
            when Stabbypossum_FS.Read_Not_Found =>
               Result := Reservation_Missing;
               return;
            when Stabbypossum_FS.Read_Too_Large =>
               Result := Reservation_Invalid;
               return;
            when Stabbypossum_FS.Read_Failed =>
               Result := Reservation_IO_Error;
               return;
            when Stabbypossum_FS.Read_Succeeded =>
               null;
         end case;

         declare
            Scan : constant Stabbypossum_JSON_Lexical_Boundary.Scan_Report :=
              Stabbypossum_JSON_Lexical_Boundary.Scan_Object
                (To_String (Raw),
                 Stabbypossum_JSON_Lexical_Boundary.ActivityPub_Document);
         begin
            if Scan.Status =
              Stabbypossum_JSON_Lexical_Boundary.Scan_Internal_Error
            then
               Result := Reservation_IO_Error;
               return;
            elsif Scan.Status /= Stabbypossum_JSON_Lexical_Boundary.Scan_OK
            then
               Result := Reservation_Invalid;
               return;
            end if;
         end;

         Value := Read (To_String (Raw));
         Result :=
           (if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value
            then Reservation_Loaded else Reservation_Invalid);
      exception
         when others =>
            Value := Stabbypossum_JSON.Create_Null;
            Result := Reservation_Invalid;
      end Load_Metadata;

      function Reservation_Valid (Value : Stabbypossum_JSON.Value) return Boolean is
      begin
         return Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value
           and then Field_Count (Value) = 6
           and then Stabbypossum_JSON.Has_Field (Value, "schema")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "schema")) =
             Stabbypossum_JSON.Integer_Value
           and then Natural_Field (Value, "schema") = Schema
           and then Stabbypossum_JSON.Has_Field (Value, "timeline")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "timeline")) =
             Stabbypossum_JSON.String_Value
           and then String_Field (Value, "timeline") =
             Timeline_Name (Target.Timeline)
           and then Stabbypossum_JSON.Has_Field (Value, "owner")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "owner"))
             = Stabbypossum_JSON.String_Value
           and then String_Field (Value, "owner") = To_String (Target.Owner)
           and then Stabbypossum_JSON.Has_Field (Value, "entry_id")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "entry_id")) =
             Stabbypossum_JSON.String_Value
           and then String_Field (Value, "entry_id") = Entry_ID
           and then Stabbypossum_JSON.Has_Field (Value, "object_id")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "object_id")) =
             Stabbypossum_JSON.String_Value
           and then String_Field (Value, "object_id") = Object_ID
           and then Stabbypossum_JSON.Has_Field (Value, "entry_key")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "entry_key")) =
             Stabbypossum_JSON.String_Value
           and then Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
             (String_Field (Value, "entry_key"));
      exception
         when others =>
            return False;
      end Reservation_Valid;

      function Frontier_Valid (Value : Stabbypossum_JSON.Value) return Boolean is
      begin
         return Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value
           and then Field_Count (Value) = 4
           and then Stabbypossum_JSON.Has_Field (Value, "schema")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "schema")) =
             Stabbypossum_JSON.Integer_Value
           and then Natural_Field (Value, "schema") = Schema
           and then Stabbypossum_JSON.Has_Field (Value, "timeline")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "timeline")) =
             Stabbypossum_JSON.String_Value
           and then String_Field (Value, "timeline") =
             Timeline_Name (Target.Timeline)
           and then Stabbypossum_JSON.Has_Field (Value, "owner")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "owner"))
             = Stabbypossum_JSON.String_Value
           and then String_Field (Value, "owner") = To_String (Target.Owner)
           and then Stabbypossum_JSON.Has_Field (Value, "last_key")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "last_key")) =
             Stabbypossum_JSON.String_Value
           and then Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
             (String_Field (Value, "last_key"));
      exception
         when others =>
            return False;
      end Frontier_Valid;

      Reservation_File : constant String :=
        Reservation_Path (Target, Entry_ID);
      Frontier_File : constant String := Reservation_Frontier_Path (Target);
      Existing_Reservation : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Existing_Frontier : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Reservation_Load : Reservation_Load_Status;
      Frontier_Load : Reservation_Load_Status;
      Journal_Entry : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      Journal_High_Water : Unbounded_String;
      Journal_State : Stabbypossum_Local_Delivery_State.Read_Status;
      Journal_Meta : Stabbypossum_Local_Delivery_State.Target_Metadata;
      Active_State : Stabbypossum_Local_Delivery_State.Activation_Status;
      Candidate : Unbounded_String := To_Unbounded_String (Suggested_Key);
      Reservation : Stabbypossum_JSON.Value := Create_Object;
      Frontier : Stabbypossum_JSON.Value := Create_Object;
      Write_Status : Stabbypossum_FS.Mutation_Status;

      procedure Fail (Value : Entry_Key_Reservation_Status) is
      begin
         if Locked then
            Timeline_Gates (Gate).Unlock;
            Locked := False;
         end if;
         Entry_Key := Null_Unbounded_String;
         Status := Value;
         Stabbypossum_Log.Error_XULF
           (Context => "local-delivery.journal",
            Event   => "reserve-entry-key-failed",
            Reason  => Entry_Key_Reservation_Status'Image (Value),
            File    => "src/storage/stabbypossum_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-2b8d6e04-7a1f-4c93-b5e2-8f0d3a6c9e17",
            Extra   =>
              Stabbypossum_Log.Field ("timeline", Timeline_Name (Target.Timeline))
              & Stabbypossum_Log.Field
                ("owner", (if To_String (Target.Owner) = ""
                           then "n/a" else To_String (Target.Owner)))
              & Stabbypossum_Log.Field ("entry-id", Entry_ID)
              & Stabbypossum_Log.Field ("object-id", Object_ID)
              & Stabbypossum_Log.Field ("suggested-key", Suggested_Key)
              & Stabbypossum_Log.Field
                ("retry",
                 (if Value in Entry_Key_Reservation_IO_Error
                    | Entry_Key_Reservation_Journal_Not_Recovered
                  then "true" else "false")),
            Required_Fields =>
              "timeline,owner,entry-id,object-id,suggested-key,retry");
      end Fail;
   begin
      Entry_Key := Null_Unbounded_String;
      if not Is_Valid (Target) then
         Status := Entry_Key_Reservation_Invalid_Target;
         return;
      elsif Entry_ID'Length not in
          1 .. Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
        or else Object_ID'Length not in
          1 .. Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
        or else not Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
          (Suggested_Key)
      then
         Status := Entry_Key_Reservation_Invalid_Identity;
         return;
      end if;

      Timeline_Gates (Gate).Lock;
      Locked := True;

      declare
         Outcome : Pending_Settlement;
      begin
         --  A pending mutation is settled here instead of closing the
         --  reservation path for good.
         Settle_Pending (Target, Outcome);
         case Outcome is
            when Pending_Corrupt =>
               Fail (Entry_Key_Reservation_Corrupt);
               return;
            when Pending_IO_Error =>
               Fail (Entry_Key_Reservation_IO_Error);
               return;
            when Pending_None | Pending_Completed | Pending_Rolled_Back =>
               null;
         end case;
      end;

      --  Find_Entry_Key and this durable reservation are deliberately two
      --  public operations.  Recheck the binding while holding the target
      --  mutation gate: an Apply may have won between the caller's lookup
      --  and this lock, and assigning a new key here would create a permanent
      --  identity conflict on replay.
      Stabbypossum_Local_Delivery_State.Activation
        (State_Target (Target), Active_State);
      if Active_State = Stabbypossum_Local_Delivery_State.State_Not_Active then
         Fail (Entry_Key_Reservation_Journal_Not_Recovered);
         return;
      elsif Active_State /= Stabbypossum_Local_Delivery_State.State_Active then
         Fail (Entry_Key_Reservation_IO_Error);
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Lookup
        (State_Target (Target), Entry_ID, Object_ID,
         Journal_Entry, Journal_State);
      case Journal_State is
         when Stabbypossum_Local_Delivery_State.State_Invalid |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Fail (Entry_Key_Reservation_Corrupt);
            return;
         when Stabbypossum_Local_Delivery_State.State_IO_Error =>
            Fail (Entry_Key_Reservation_IO_Error);
            return;
         when Stabbypossum_Local_Delivery_State.State_Found =>
            Entry_Key := Journal_Entry.Entry_Key;
            Status := Entry_Key_Reservation_Reused;
            Timeline_Gates (Gate).Unlock;
            Locked := False;
            return;
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            null;
      end case;

      Load_Metadata
        (Reservation_File, Existing_Reservation, Reservation_Load);
      case Reservation_Load is
         when Reservation_Loaded =>
            if not Reservation_Valid (Existing_Reservation) then
               Fail (Entry_Key_Reservation_Corrupt);
            elsif not Stabbypossum_FS.Sync_Storage_File_Under
              (To_String (Target.Storage_Root), Reservation_File)
            then
               Fail (Entry_Key_Reservation_IO_Error);
            else
               Entry_Key := To_Unbounded_String
                 (String_Field (Existing_Reservation, "entry_key"));
               Status := Entry_Key_Reservation_Reused;
               Timeline_Gates (Gate).Unlock;
               Locked := False;
            end if;
            return;
         when Reservation_Invalid =>
            Fail (Entry_Key_Reservation_Corrupt);
            return;
         when Reservation_IO_Error =>
            Fail (Entry_Key_Reservation_IO_Error);
            return;
         when Reservation_Missing =>
            null;
      end case;

      Stabbypossum_Local_Delivery_State.Read_Target_Metadata
        (State_Target (Target), Journal_Meta, Journal_State);
      case Journal_State is
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            Fail (Entry_Key_Reservation_Journal_Not_Recovered);
            return;
         when Stabbypossum_Local_Delivery_State.State_Invalid |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Fail (Entry_Key_Reservation_Corrupt);
            return;
         when Stabbypossum_Local_Delivery_State.State_IO_Error =>
            Fail (Entry_Key_Reservation_IO_Error);
            return;
         when Stabbypossum_Local_Delivery_State.State_Found =>
            Journal_High_Water := Journal_Meta.High_Water;
      end case;

      Candidate := To_Unbounded_String
        (Stabbypossum_Local_Delivery_Helpers.Select_Reservation_Key
           (Candidate    => To_String (Candidate),
            Frontier     => To_String (Journal_High_Water),
            Has_Frontier => Length (Journal_High_Water) > 0));
      if Length (Candidate) = 0 then
         Fail (Entry_Key_Reservation_Exhausted);
         return;
      end if;

      Load_Metadata (Frontier_File, Existing_Frontier, Frontier_Load);
      case Frontier_Load is
         when Reservation_Loaded =>
            if not Frontier_Valid (Existing_Frontier) then
               Fail (Entry_Key_Reservation_Corrupt);
               return;
            else
               Candidate := To_Unbounded_String
                 (Stabbypossum_Local_Delivery_Helpers.Select_Reservation_Key
                    (Candidate    => To_String (Candidate),
                     Frontier     =>
                       String_Field (Existing_Frontier, "last_key"),
                     Has_Frontier => True));
               if Length (Candidate) = 0 then
                  Fail (Entry_Key_Reservation_Exhausted);
                  return;
               end if;
            end if;
         when Reservation_Missing =>
            null;
         when Reservation_Invalid =>
            Fail (Entry_Key_Reservation_Corrupt);
            return;
         when Reservation_IO_Error =>
            Fail (Entry_Key_Reservation_IO_Error);
            return;
      end case;

      Stabbypossum_JSON.Set_Field (Frontier, "schema", Schema);
      Stabbypossum_JSON.Set_Field (Frontier, "timeline", Timeline_Name (Target.Timeline));
      Stabbypossum_JSON.Set_Field (Frontier, "owner", To_String (Target.Owner));
      Stabbypossum_JSON.Set_Field (Frontier, "last_key", To_String (Candidate));
      if not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
        (Root      => To_String (Target.Storage_Root),
         Path      => Frontier_File,
         Value     => Write (Frontier),
         Overwrite => True)
      then
         Fail (Entry_Key_Reservation_IO_Error);
         return;
      end if;

      Stabbypossum_JSON.Set_Field (Reservation, "schema", Schema);
      Stabbypossum_JSON.Set_Field (Reservation, "timeline", Timeline_Name (Target.Timeline));
      Stabbypossum_JSON.Set_Field (Reservation, "owner", To_String (Target.Owner));
      Stabbypossum_JSON.Set_Field (Reservation, "entry_id", Entry_ID);
      Stabbypossum_JSON.Set_Field (Reservation, "object_id", Object_ID);
      Stabbypossum_JSON.Set_Field (Reservation, "entry_key", To_String (Candidate));
      Stabbypossum_FS.Write_Durable_New_Storage_File_Under
        (Root   => To_String (Target.Storage_Root),
         Path   => Reservation_File,
         Value  => Write (Reservation),
         Status => Write_Status);
      case Write_Status is
         when Stabbypossum_FS.Mutation_Succeeded =>
            Entry_Key := Candidate;
            Status := Entry_Key_Reserved;
         when Stabbypossum_FS.Target_Exists | Stabbypossum_FS.Ambiguous_Result =>
            Load_Metadata
              (Reservation_File, Existing_Reservation, Reservation_Load);
            if Reservation_Load = Reservation_Loaded
              and then Reservation_Valid (Existing_Reservation)
              and then Stabbypossum_FS.Sync_Storage_File_Under
                (To_String (Target.Storage_Root), Reservation_File)
            then
               Entry_Key := To_Unbounded_String
                 (String_Field (Existing_Reservation, "entry_key"));
               Status := Entry_Key_Reservation_Reused;
            elsif Reservation_Load = Reservation_Loaded
              or else Reservation_Load = Reservation_Invalid
            then
               Fail (Entry_Key_Reservation_Corrupt);
               return;
            else
               Fail (Entry_Key_Reservation_IO_Error);
               return;
            end if;
         when Stabbypossum_FS.Source_Missing
            | Stabbypossum_FS.Directory_Not_Empty
            | Stabbypossum_FS.Invalid_Path
            | Stabbypossum_FS.IO_Failure =>
            Fail (Entry_Key_Reservation_IO_Error);
            return;
      end case;

      Timeline_Gates (Gate).Unlock;
      Locked := False;
   exception
      when others =>
         if Locked then
            Timeline_Gates (Gate).Unlock;
         end if;
         Entry_Key := Null_Unbounded_String;
         Status := Entry_Key_Reservation_IO_Error;
   end Reserve_Entry_Key;

   procedure Find_Entry_State
     (Target            : Delivery_Target;
      Entry_ID          : String;
      Object_ID         : String;
      Entry_Key         : out Unbounded_String;
      Last_Mutation_Key : out Unbounded_String;
      Status            : out Entry_Key_Lookup_Status)
   is
      Last_Operation : Mutation_Operation;
   begin
      Find_Entry_State
        (Target, Entry_ID, Object_ID, Entry_Key, Last_Mutation_Key,
         Last_Operation, Status);
   end Find_Entry_State;

   procedure Find_Entry_State
     (Target            : Delivery_Target;
      Entry_ID          : String;
      Object_ID         : String;
      Entry_Key         : out Unbounded_String;
      Last_Mutation_Key : out Unbounded_String;
      Last_Operation    : out Mutation_Operation;
      Status            : out Entry_Key_Lookup_Status)
   is
      Value : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      State : Stabbypossum_Local_Delivery_State.Read_Status;
      Active : Stabbypossum_Local_Delivery_State.Activation_Status;
   begin
      Entry_Key := Null_Unbounded_String;
      Last_Mutation_Key := Null_Unbounded_String;
      Last_Operation := Delete_Operation;
      if not Is_Valid (Target) then
         Status := Entry_Key_Invalid_Target;
         return;
      elsif (Entry_ID = "" and then Object_ID = "")
        or else Entry_ID'Length >
          Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
        or else Object_ID'Length >
          Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
      then
         Status := Entry_Key_Invalid_Identity;
         return;
      end if;

      Stabbypossum_Local_Delivery_State.Activation (State_Target (Target), Active);
      if Active = Stabbypossum_Local_Delivery_State.State_Not_Active then
         Status := Entry_Key_Journal_Not_Recovered;
         return;
      elsif Active /= Stabbypossum_Local_Delivery_State.State_Active then
         Status := Entry_Key_Journal_IO_Error;
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Lookup
        (State_Target (Target), Entry_ID, Object_ID, Value, State);
      case State is
         when Stabbypossum_Local_Delivery_State.State_Invalid |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Status :=
              (if Is_Identity_Mismatch (Target, Entry_ID, Object_ID)
               then Entry_Key_Identity_Mismatch
               else Entry_Key_Journal_Corrupt);
         when Stabbypossum_Local_Delivery_State.State_IO_Error =>
            Status := Entry_Key_Journal_IO_Error;
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            Status := Entry_Key_Not_Found;
         when Stabbypossum_Local_Delivery_State.State_Found =>
            Entry_Key := Value.Entry_Key;
            Last_Mutation_Key := Value.Mutation_Key;
            Last_Operation := Value.Operation;
            Status := Entry_Key_Found;
      end case;
   exception
      when others =>
         Entry_Key := Null_Unbounded_String;
         Last_Mutation_Key := Null_Unbounded_String;
         Last_Operation := Delete_Operation;
         Status := Entry_Key_Journal_IO_Error;
   end Find_Entry_State;

   procedure Scan_State
     (Target   : Delivery_Target;
      Process  : not null access procedure
        (Object_ID, Entry_Key, Created_At : String; Live : Boolean);
      Complete : out Boolean)
   is
      Active   : Stabbypossum_Local_Delivery_State.Activation_Status;
      Records  : Natural;
      Recovery : Journal_Recovery_Status;
      Read     : Stabbypossum_Local_Delivery_State.Read_Status;
      use type Stabbypossum_Local_Delivery_State.Read_Status;

      procedure Pass_On
        (Metadata : Stabbypossum_Local_Delivery_State.Entry_Metadata;
         Created_At : String) is
      begin
         Process
           (To_String (Metadata.Object_ID), To_String (Metadata.Entry_Key),
            Created_At,
            Live => Metadata.Operation /= Delete_Operation);
      end Pass_On;
   begin
      Complete := False;
      if not Is_Valid (Target) then
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Activation (State_Target (Target), Active);
      if Active = Stabbypossum_Local_Delivery_State.State_Not_Active then
         Recover_Journal (Target, Records, Recovery);
         if Recovery not in Journal_Recovery_Ready | Journal_Recovery_Empty then
            return;
         end if;
      elsif Active /= Stabbypossum_Local_Delivery_State.State_Active then
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Scan_Entries
        (State_Target (Target), Pass_On'Access, Read);
      Complete := Read = Stabbypossum_Local_Delivery_State.State_Found;
   exception
      when others =>
         Complete := False;
   end Scan_State;

   procedure Find_Entry_Identity
     (Target    : Delivery_Target;
      Object_ID : String;
      Entry_ID  : out Unbounded_String;
      Entry_Key : out Unbounded_String;
      Live      : out Boolean;
      Status    : out Entry_Key_Lookup_Status)
   is
      Value : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      State : Stabbypossum_Local_Delivery_State.Read_Status;
      Active : Stabbypossum_Local_Delivery_State.Activation_Status;
   begin
      Entry_ID := Null_Unbounded_String;
      Entry_Key := Null_Unbounded_String;
      Live := False;
      if not Is_Valid (Target) then
         Status := Entry_Key_Invalid_Target;
         return;
      elsif Object_ID'Length not in
        1 .. Stabbypossum_Local_Delivery_Helpers.Max_Identity_Bytes
      then
         Status := Entry_Key_Invalid_Identity;
         return;
      end if;

      Stabbypossum_Local_Delivery_State.Activation (State_Target (Target), Active);
      if Active = Stabbypossum_Local_Delivery_State.State_Not_Active then
         Status := Entry_Key_Journal_Not_Recovered;
         return;
      elsif Active /= Stabbypossum_Local_Delivery_State.State_Active then
         Status := Entry_Key_Journal_IO_Error;
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Lookup
        (State_Target (Target), "", Object_ID, Value, State);
      case State is
         when Stabbypossum_Local_Delivery_State.State_Invalid |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Status := Entry_Key_Journal_Corrupt;
         when Stabbypossum_Local_Delivery_State.State_IO_Error =>
            Status := Entry_Key_Journal_IO_Error;
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            Status := Entry_Key_Not_Found;
         when Stabbypossum_Local_Delivery_State.State_Found =>
            Entry_ID := Value.Entry_ID;
            Entry_Key := Value.Entry_Key;
            Live := Value.Operation = Upsert_Operation;
            Status := Entry_Key_Found;
      end case;
   exception
      when others =>
         Entry_ID := Null_Unbounded_String;
         Entry_Key := Null_Unbounded_String;
         Live := False;
         Status := Entry_Key_Journal_IO_Error;
   end Find_Entry_Identity;

   procedure Live_Count
     (Target : Delivery_Target;
      Count  : out Natural;
      Status : out Live_Count_Status)
   is
      Meta : Stabbypossum_Local_Delivery_State.Target_Metadata;
      Read_State : Stabbypossum_Local_Delivery_State.Read_Status;
      Active : Stabbypossum_Local_Delivery_State.Activation_Status;
      Gate : constant Gate_Index := Gate_For (Target);
      Outcome : Pending_Settlement;
   begin
      Count := 0;
      if not Is_Valid (Target) then
         Status := Live_Count_Invalid_Target;
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Activation (State_Target (Target), Active);
      if Active = Stabbypossum_Local_Delivery_State.State_Not_Active then
         Status := Live_Count_Journal_Not_Recovered;
         return;
      elsif Active /= Stabbypossum_Local_Delivery_State.State_Active then
         Status := Live_Count_Journal_IO_Error;
         return;
      end if;
      Timeline_Gates (Gate).Lock;
      Settle_Pending (Target, Outcome);
      Timeline_Gates (Gate).Unlock;
      case Outcome is
         when Pending_Corrupt =>
            Status := Live_Count_Journal_Corrupt;
            return;
         when Pending_IO_Error =>
            Status := Live_Count_Journal_IO_Error;
            return;
         when Pending_None | Pending_Completed | Pending_Rolled_Back =>
            null;
      end case;
      Stabbypossum_Local_Delivery_State.Read_Target_Metadata
        (State_Target (Target), Meta, Read_State);
      case Read_State is
         when Stabbypossum_Local_Delivery_State.State_Found =>
            Count := Meta.Live_Count;
            Status := Live_Count_Read;
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            Status := Live_Count_Journal_Not_Recovered;
         when Stabbypossum_Local_Delivery_State.State_Invalid |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Status := Live_Count_Journal_Corrupt;
         when Stabbypossum_Local_Delivery_State.State_IO_Error =>
            Status := Live_Count_Journal_IO_Error;
      end case;
   exception
      when others =>
         Count := 0;
         Status := Live_Count_Journal_IO_Error;
   end Live_Count;

   --  Resolve a mutation left pending by an interrupted Apply so that the
   --  journal never stays closed.  The caller holds the target gate.  A
   --  pending whose point record already reached disk is completed forward
   --  (an update overwrote the previous record and cannot be undone); any
   --  other pending is rolled back: its orphan aliases are removed and the
   --  accounting stays at, or is restored to, the pre-mutation state.
   procedure Settle_Pending
     (Target  : Delivery_Target;
      Outcome : out Pending_Settlement)
   is
      Pending, State_Record, Entry_Record : Stabbypossum_JSON.Value;
      Mutation : Timeline_Mutation;
      Before_Meta, After_Meta, Meta :
        Stabbypossum_Local_Delivery_State.Target_Metadata;
      Read_State, Entry_State : Stabbypossum_Local_Delivery_State.Read_Status;
      Write_State : Stabbypossum_Local_Delivery_State.Write_Status;
      Entry_Meta : Stabbypossum_Local_Delivery_State.Entry_Metadata;
      Removed : Natural := 0;
      Meta_Restored : Boolean := False;
      Decoded : Boolean := False;

      procedure Log (Failure : Boolean; Event, Reason : String) is
         Extra : constant String :=
           Stabbypossum_Log.Field ("timeline", Timeline_Name (Target.Timeline))
           & Stabbypossum_Log.Field
             ("owner", (if To_String (Target.Owner) = ""
                        then "n/a" else To_String (Target.Owner)))
           & Stabbypossum_Log.Field ("decoded", (if Decoded then "true" else "false"))
           & Stabbypossum_Log.Field ("entry-id", To_String (Mutation.Entry_ID))
           & Stabbypossum_Log.Field ("entry-key", To_String (Mutation.Entry_Key))
           & Stabbypossum_Log.Field
             ("mutation-key", To_String (Mutation.Mutation_Key))
           & Stabbypossum_Log.Field
             ("operation",
              Stabbypossum_Local_Delivery_Helpers.Operation_Name
                (Mutation.Operation))
           & Stabbypossum_Log.Field ("meta-generation", Meta.Generation)
           & Stabbypossum_Log.Field ("meta-journal-count", Meta.Journal_Count)
           & Stabbypossum_Log.Field ("meta-live-count", Meta.Live_Count)
           & Stabbypossum_Log.Field ("before-generation", Before_Meta.Generation)
           & Stabbypossum_Log.Field ("after-generation", After_Meta.Generation)
           & Stabbypossum_Log.Field ("aliases-removed", Removed)
           & Stabbypossum_Log.Field
             ("meta-restored", (if Meta_Restored then "true" else "false"))
           & Stabbypossum_Log.Field ("retry", (if Failure then "true" else "false"));
         Required : constant String :=
           "timeline,owner,decoded,entry-id,entry-key,mutation-key,operation,"
           & "meta-generation,meta-journal-count,meta-live-count,"
           & "before-generation,after-generation,aliases-removed,"
           & "meta-restored,retry";
      begin
         if Failure then
            Stabbypossum_Log.Error_XULF
              (Context => "local-delivery.journal",
               Event   => Event,
               Reason  => Reason,
               File    => "src/storage/stabbypossum_local_delivery.adb",
               Line    => 1,
               Site    => "xulf-7c2e4b1a-5d93-4f08-9a6e-1b0c8d7e2f31",
               Extra   => Extra,
               Required_Fields => Required);
         else
            Stabbypossum_Log.Info_XULF
              (Context => "local-delivery.journal",
               Event   => Event,
               Reason  => Reason,
               File    => "src/storage/stabbypossum_local_delivery.adb",
               Line    => 1,
               Site    => "xulf-9f4a2d60-3b7c-4e15-8c2d-6a1e0b5f7d42",
               Extra   => Extra,
               Required_Fields => Required);
         end if;
      end Log;

      procedure Clear (Result : Pending_Settlement; Reason : String) is
      begin
         Stabbypossum_Local_Delivery_State.Clear_Pending
           (State_Target (Target), Write_State);
         if Write_State not in
           Stabbypossum_Local_Delivery_State.State_Written |
           Stabbypossum_Local_Delivery_State.State_Already_Current
         then
            Outcome := Pending_IO_Error;
            Log (True, "pending-settle-failed",
                 "clear-pending-" & Stabbypossum_Local_Delivery_State
                   .Write_Status'Image (Write_State));
            return;
         end if;
         Outcome := Result;
         Log (False, "pending-settled", Reason);
      end Clear;
   begin
      Outcome := Pending_None;
      Stabbypossum_Local_Delivery_State.Read_Pending
        (State_Target (Target), Pending, Read_State);
      case Read_State is
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            return;
         when Stabbypossum_Local_Delivery_State.State_Found =>
            null;
         when Stabbypossum_Local_Delivery_State.State_Invalid =>
            --  An unparseable intent carries no recoverable state; the
            --  on-disk metadata stays authoritative and the intent goes.
            Log (True, "pending-unreadable", "pending-json-invalid-discarding");
            Clear (Pending_Rolled_Back, "unreadable-intent-discarded");
            return;
         when Stabbypossum_Local_Delivery_State.State_IO_Error |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Outcome := Pending_IO_Error;
            Log (True, "pending-settle-failed",
                 "read-pending-" & Stabbypossum_Local_Delivery_State
                   .Read_Status'Image (Read_State));
            return;
      end case;

      Decoded := Decode_Pending
        (Target, Pending, Mutation, State_Record, Before_Meta, After_Meta);
      if not Decoded then
         Log (True, "pending-unreadable", "pending-decode-failed-discarding");
         Clear (Pending_Rolled_Back, "undecodable-intent-discarded");
         return;
      end if;

      Stabbypossum_Local_Delivery_State.Read_Target_Metadata
        (State_Target (Target), Meta, Read_State);
      case Read_State is
         when Stabbypossum_Local_Delivery_State.State_Found =>
            null;
         when Stabbypossum_Local_Delivery_State.State_Missing =>
            --  The intent is the only surviving snapshot of the accounting.
            Meta := Before_Meta;
            Meta_Restored := True;
            Log (True, "pending-metadata-missing",
                 "restoring-pre-mutation-metadata-from-intent");
         when Stabbypossum_Local_Delivery_State.State_Invalid |
              Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
            Outcome := Pending_Corrupt;
            Log (True, "pending-settle-failed", "target-metadata-invalid");
            return;
         when Stabbypossum_Local_Delivery_State.State_IO_Error =>
            Outcome := Pending_IO_Error;
            Log (True, "pending-settle-failed", "target-metadata-io-error");
            return;
      end case;

      if Same_Target_Meta (Meta, After_Meta) then
         --  Everything but the intent removal already committed.
         Clear (Pending_Completed, "metadata-already-after-intent-cleared");
         return;
      end if;

      Stabbypossum_Local_Delivery_State.Read_Record
        (State_Target (Target), To_String (Mutation.Entry_ID),
         Entry_Record, Entry_Meta, Entry_State);
      if Entry_State = Stabbypossum_Local_Delivery_State.State_Found
        and then Entry_Meta.Mutation_Key = Mutation.Mutation_Key
      then
         --  The point record is durable: finish the commit it belongs to.
         Stabbypossum_Local_Delivery_State.Write_Target_Metadata
           (State_Target (Target), After_Meta, Write_State);
         if Write_State /= Stabbypossum_Local_Delivery_State.State_Written then
            Outcome := Pending_IO_Error;
            Log (True, "pending-settle-failed",
                 "write-after-metadata-" & Stabbypossum_Local_Delivery_State
                   .Write_Status'Image (Write_State));
            return;
         end if;
         Meta := After_Meta;
         Clear (Pending_Completed, "point-record-durable-completed-forward");
         return;
      end if;

      --  No durable point record for this mutation: roll back to the
      --  pre-mutation accounting and drop whatever aliases it left behind.
      if Meta_Restored or else not Same_Target_Meta (Meta, Before_Meta) then
         if not Meta_Restored then
            Log (True, "pending-metadata-mismatch",
                 "metadata-matches-neither-before-nor-after-restoring-before");
         end if;
         Stabbypossum_Local_Delivery_State.Write_Target_Metadata
           (State_Target (Target), Before_Meta, Write_State);
         if Write_State /= Stabbypossum_Local_Delivery_State.State_Written then
            Outcome := Pending_IO_Error;
            Log (True, "pending-settle-failed",
                 "write-before-metadata-" & Stabbypossum_Local_Delivery_State
                   .Write_Status'Image (Write_State));
            return;
         end if;
         Meta := Before_Meta;
         Meta_Restored := True;
      end if;
      Stabbypossum_Local_Delivery_State.Rollback_Aliases
        (State_Target (Target),
         State_Metadata
           (Mutation,
            Accounting_Generation => After_Meta.Generation,
            Journal_Count_After   => After_Meta.Journal_Count,
            Live_Count_After      => After_Meta.Live_Count,
            High_Water_After      => To_String (After_Meta.High_Water)),
         Removed, Write_State);
      if Write_State /= Stabbypossum_Local_Delivery_State.State_Written then
         Outcome := Pending_IO_Error;
         Log (True, "pending-settle-failed",
              "rollback-aliases-" & Stabbypossum_Local_Delivery_State
                .Write_Status'Image (Write_State));
         return;
      end if;
      Clear (Pending_Rolled_Back,
             (if Entry_State = Stabbypossum_Local_Delivery_State.State_Missing
              then "point-record-absent-rolled-back"
              else "point-record-predates-mutation-rolled-back"));
   exception
      when Error : others =>
         Outcome := Pending_IO_Error;
         Log (True, "pending-settle-failed",
              "exception-" & Ada.Exceptions.Exception_Name (Error));
   end Settle_Pending;

   procedure Recover_Journal
     (Target       : Delivery_Target;
      Record_Count : out Natural;
      Status       : out Journal_Recovery_Status)
   is
      Gate       : constant Gate_Index := Gate_For (Target);
      Locked     : Boolean := False;
      Root       : constant String := Journal_Root (Target);
      Temporary_Count : Natural := 0;
      Corrupt    : Boolean := False;
      IO_Error   : Boolean := False;
      Over_Bound : Boolean := False;
      Active     : Stabbypossum_Local_Delivery_State.Activation_Status;
      State_Read : Stabbypossum_Local_Delivery_State.Read_Status;
      State_Write : Stabbypossum_Local_Delivery_State.Write_Status;
      Meta       : Stabbypossum_Local_Delivery_State.Target_Metadata;
      Point_Count : Natural := 0;

      procedure Inspect_File (Path : String) is
         Name     : constant String := Ada.Directories.Simple_Name (Path);
         Mutation : Timeline_Mutation;
         Load     : Load_Status;
         Existing : Stabbypossum_Local_Delivery_State.Entry_Metadata;
         Existing_Status : Stabbypossum_Local_Delivery_State.Read_Status;
         Should_Write : Boolean := False;
      begin
         case Stabbypossum_Local_Delivery_Helpers.Classify_Journal_File (Name) is
            when Stabbypossum_Local_Delivery_Helpers.Journal_Temporary =>
               if Temporary_Count < Natural'Last then
                  Temporary_Count := Temporary_Count + 1;
               end if;
               if not Stabbypossum_FS.Durable_Delete_Storage_File_Under
                 (To_String (Target.Storage_Root), Path)
               then
                  IO_Error := True;
               end if;
            when Stabbypossum_Local_Delivery_Helpers.Journal_Unknown =>
               Corrupt := True;
            when Stabbypossum_Local_Delivery_Helpers.Journal_Record =>
               if Record_Count = Natural'Last then
                  Over_Bound := True;
                  return;
               end if;
               Load_Journal_Mutation (Target, Path, Mutation, Load);
               if Load = Load_IO_Error or else Load = Load_Missing then
                  IO_Error := True;
               elsif Load /= Load_OK then
                  Corrupt := True;
               else
                  Record_Count := Record_Count + 1;
                  Stabbypossum_Local_Delivery_State.Lookup
                    (State_Target (Target),
                     To_String (Mutation.Entry_ID),
                     To_String (Mutation.Object_ID),
                     Existing, Existing_Status);
                  case Existing_Status is
                     when Stabbypossum_Local_Delivery_State.State_Missing =>
                        --  A delta without its entry has nothing to bind.
                        Should_Write := Mutation.Counter_Kind = No_Counter;
                     when Stabbypossum_Local_Delivery_State.State_Found =>
                        declare
                           Binding : constant
                             Stabbypossum_Local_Delivery_Helpers
                               .Identity_Binding_Decision :=
                                 Stabbypossum_Local_Delivery_Helpers
                                   .Decide_Identity_Binding
                                     (Existing              => True,
                                      Existing_Entry_Key    =>
                                        To_String (Existing.Entry_Key),
                                      Existing_Object_ID    =>
                                        To_String (Existing.Object_ID),
                                      Existing_Mutation_Key =>
                                        To_String (Existing.Mutation_Key),
                                      Incoming_Entry_Key    =>
                                        To_String (Mutation.Entry_Key),
                                      Incoming_Object_ID    =>
                                        To_String (Mutation.Object_ID),
                                      Incoming_Mutation_Key =>
                                        To_String (Mutation.Mutation_Key));
                           Decision : constant
                             Stabbypossum_Local_Delivery_Helpers
                               .Mutation_Decision :=
                                 Stabbypossum_Local_Delivery_Helpers
                                   .Decide_Mutation
                                     (Existing           => True,
                                      Existing_Operation => Existing.Operation,
                                      Existing_Key       =>
                                        To_String (Existing.Mutation_Key),
                                      Existing_Revision  =>
                                        To_String (Existing.Revision),
                                      Incoming_Operation => Mutation.Operation,
                                      Incoming_Key       =>
                                        To_String (Mutation.Mutation_Key),
                                      Incoming_Revision  =>
                                        (if Mutation.Counter_Kind /= No_Counter
                                         then To_String (Existing.Revision)
                                         else To_String (Mutation.Revision)));
                        begin
                           if Binding = Stabbypossum_Local_Delivery_Helpers
                             .Reject_Identity_Conflict
                             or else Decision = Stabbypossum_Local_Delivery_Helpers
                               .Reject_Conflict
                           then
                              Corrupt := True;
                           elsif Binding = Stabbypossum_Local_Delivery_Helpers
                             .Admit_Identity
                             and then Decision = Stabbypossum_Local_Delivery_Helpers
                               .Apply_Mutation
                           then
                              --  A delta re-binds the live entry it edited
                              --  and preserves that entry's source revision.
                              Should_Write :=
                                Mutation.Counter_Kind = No_Counter
                                or else Existing.Operation = Upsert_Operation;
                              if Mutation.Counter_Kind /= No_Counter then
                                 Mutation := Effective_Mutation
                                   (Mutation, To_String (Existing.Revision));
                              end if;
                           end if;
                        end;
                     when Stabbypossum_Local_Delivery_State.State_Invalid |
                          Stabbypossum_Local_Delivery_State.State_Invalid_Target =>
                        Corrupt := True;
                     when Stabbypossum_Local_Delivery_State.State_IO_Error =>
                        IO_Error := True;
                  end case;
                  if Should_Write and then not Corrupt and then not IO_Error then
                     Stabbypossum_Local_Delivery_State.Write_Record
                       (State_Target (Target),
                        Make_State_Record
                          (Target, Mutation,
                           Accounting_Generation => 0,
                           Journal_Count_After   => 0,
                           Live_Count_After      => 0,
                           High_Water_After      =>
                             To_String (Mutation.Entry_Key)),
                        State_Metadata
                          (Mutation,
                           Accounting_Generation => 0,
                           Journal_Count_After   => 0,
                           Live_Count_After      => 0,
                           High_Water_After      =>
                             To_String (Mutation.Entry_Key)),
                        State_Write);
                     if State_Write not in
                       Stabbypossum_Local_Delivery_State.State_Written |
                       Stabbypossum_Local_Delivery_State.State_Already_Current
                     then
                        if State_Write = Stabbypossum_Local_Delivery_State
                          .State_Write_Conflict
                        then
                           Corrupt := True;
                        else
                           IO_Error := True;
                        end if;
                     end if;
                  end if;
               end if;
         end case;
      exception
         when others =>
            IO_Error := True;
      end Inspect_File;

      procedure Inspect_Directory (Path : String) is
         pragma Unreferenced (Path);
      begin
         Corrupt := True;
      end Inspect_Directory;

      procedure Finish (Result : Journal_Recovery_Status) is
      begin
         Status := Result;
         if Locked then
            Timeline_Gates (Gate).Unlock;
            Locked := False;
         end if;
         Stabbypossum_Log.Debug_XULF
           (Context => "local-delivery.journal",
            Event   => "recover",
            Reason  => Journal_Recovery_Status'Image (Result),
            File    => "src/storage/stabbypossum_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-3a82d8a9-6837-490b-8904-7469ca11e769",
            Extra   =>
              Stabbypossum_Log.Field
                ("timeline", Timeline_Name (Target.Timeline))
              & Stabbypossum_Log.Field
                ("owner", (if To_String (Target.Owner) = ""
                           then "n/a" else To_String (Target.Owner)))
              & Stabbypossum_Log.Field ("record-count", Record_Count)
              & Stabbypossum_Log.Field
                ("temporary-count", Temporary_Count)
              & Stabbypossum_Log.Field
                ("retry", (if Result = Journal_Recovery_IO_Error
                           then "true" else "false")),
            Required_Fields =>
              "timeline,owner,record-count,temporary-count,retry");
      end Finish;
   begin
      Record_Count := 0;
      if not Is_Valid (Target) then
         Status := Journal_Recovery_Invalid_Target;
         return;
      end if;
      Timeline_Gates (Gate).Lock;
      Locked := True;
      Stabbypossum_Local_Delivery_State.Activation
        (State_Target (Target), Active);
      if Active = Stabbypossum_Local_Delivery_State.State_Active then
         declare
            Outcome : Pending_Settlement;
         begin
            --  An interrupted mutation must never keep the journal closed:
            --  settle it now, then continue on the ordinary metadata path.
            Settle_Pending (Target, Outcome);
            case Outcome is
               when Pending_Corrupt =>
                  Finish (Journal_Recovery_Corrupt);
                  return;
               when Pending_IO_Error =>
                  Finish (Journal_Recovery_IO_Error);
                  return;
               when Pending_None | Pending_Completed | Pending_Rolled_Back =>
                  null;
            end case;
         end;
         Stabbypossum_Local_Delivery_State.Read_Target_Metadata
           (State_Target (Target), Meta, State_Read);
         if State_Read = Stabbypossum_Local_Delivery_State.State_Found then
            Record_Count := Meta.Journal_Count;
            Finish
              (if Record_Count = 0
               then Journal_Recovery_Empty else Journal_Recovery_Ready);
         elsif State_Read = Stabbypossum_Local_Delivery_State.State_Invalid then
            Finish (Journal_Recovery_Corrupt);
         else
            Finish (Journal_Recovery_IO_Error);
         end if;
         return;
      elsif Active /= Stabbypossum_Local_Delivery_State.State_Not_Active then
         Finish
           (if Active = Stabbypossum_Local_Delivery_State.State_Activation_Invalid
            then Journal_Recovery_Corrupt else Journal_Recovery_IO_Error);
         return;
      end if;

      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), Root)
      is
         when Stabbypossum_FS.Probe_Missing =>
            null;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Finish (Journal_Recovery_IO_Error);
            return;
         when Stabbypossum_FS.Probe_Present =>
            null;
      end case;
      if Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), Root) = Stabbypossum_FS.Probe_Present
        and then
          (not Stabbypossum_FS.Scan_Immediate_Files_Under
             (Root, Inspect_File'Access)
           or else not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
             (Root, Inspect_Directory'Access))
      then
         IO_Error := True;
      end if;
      if IO_Error then
         Finish (Journal_Recovery_IO_Error);
         return;
      elsif Over_Bound then
         Finish (Journal_Recovery_Bound_Exceeded);
         return;
      elsif Corrupt then
         Finish (Journal_Recovery_Corrupt);
         return;
      end if;

      Stabbypossum_Local_Delivery_State.Rebuild_Target_Metadata
        (State_Target (Target), Point_Count, Meta, State_Read);
      if State_Read /= Stabbypossum_Local_Delivery_State.State_Found then
         Finish
           (if State_Read = Stabbypossum_Local_Delivery_State.State_Invalid
            then Journal_Recovery_Corrupt else Journal_Recovery_IO_Error);
         return;
      end if;
      Meta.Generation := 1;
      Meta.Journal_Count := Record_Count;
      Meta.Valid := True;
      Stabbypossum_Local_Delivery_State.Write_Target_Metadata
        (State_Target (Target), Meta, State_Write);
      if State_Write /= Stabbypossum_Local_Delivery_State.State_Written then
         Finish (Journal_Recovery_IO_Error);
         return;
      end if;
      Stabbypossum_Local_Delivery_State.Activate
        (State_Target (Target), State_Write);
      if State_Write not in Stabbypossum_Local_Delivery_State.State_Written |
        Stabbypossum_Local_Delivery_State.State_Already_Current
      then
         Finish
           (if State_Write = Stabbypossum_Local_Delivery_State.State_Write_Conflict
            then Journal_Recovery_Corrupt else Journal_Recovery_IO_Error);
         return;
      end if;
      Finish
        (if Record_Count = 0
         then Journal_Recovery_Empty else Journal_Recovery_Ready);
   exception
      when others =>
         if Locked then
            Timeline_Gates (Gate).Unlock;
         end if;
         Status := Journal_Recovery_IO_Error;
   end Recover_Journal;

   procedure Replay_Journal
     (Target      : Delivery_Target;
      Cursor      : Journal_Cursor;
      Limit       : Positive;
      Next_Cursor : out Journal_Cursor;
      Has_More    : out Boolean;
      Processed   : out Natural;
      Status      : out Journal_Replay_Status)
   is
      Root       : constant String := Journal_Root (Target);
      Candidates : Text_Vectors.Vector;
      Corrupt    : Boolean := False;
      Active      : Stabbypossum_Local_Delivery_State.Activation_Status;

      procedure Add_Candidate (Name : String) is
         Capacity : constant Positive := Limit + 1;
      begin
         if Name <= To_String (Cursor.After_Record) then
            return;
         end if;
         Candidates.Append (Name);
         if Candidates.Length > 1 then
            for Position in reverse 2 .. Natural (Candidates.Length) loop
               exit when Candidates.Element (Position - 1) <=
                 Candidates.Element (Position);
               declare
                  Earlier : constant String := Candidates.Element (Position - 1);
               begin
                  Candidates.Replace_Element
                    (Position - 1, Candidates.Element (Position));
                  Candidates.Replace_Element (Position, Earlier);
               end;
            end loop;
         end if;
         if Natural (Candidates.Length) > Capacity then
            Candidates.Delete_Last;
         end if;
      end Add_Candidate;

      procedure Inspect_File (Path : String) is
         Name : constant String := Ada.Directories.Simple_Name (Path);
      begin
         if Stabbypossum_Local_Delivery_Helpers.Classify_Journal_File (Name) =
           Stabbypossum_Local_Delivery_Helpers.Journal_Record
         then
            Add_Candidate (Name);
         else
            Corrupt := True;
         end if;
      exception
         when others =>
            Corrupt := True;
      end Inspect_File;

      procedure Inspect_Directory (Path : String) is
         pragma Unreferenced (Path);
      begin
         Corrupt := True;
      end Inspect_Directory;
   begin
      Next_Cursor := Null_Journal_Cursor;
      Has_More := False;
      Processed := 0;
      if not Is_Valid (Target) then
         Status := Journal_Invalid_Target;
         return;
      elsif not Cursor.Valid
        or else Cursor.Target_Timeline /= Target.Timeline
        or else Cursor.Target_Owner /= Target.Owner
        or else
          (To_String (Cursor.After_Record) /= ""
           and then
             Stabbypossum_Local_Delivery_Helpers.Classify_Journal_File
               (To_String (Cursor.After_Record)) /=
                 Stabbypossum_Local_Delivery_Helpers.Journal_Record)
      then
         Status := Journal_Invalid_Cursor;
         return;
      elsif Limit >
        Stabbypossum_Local_Delivery_Helpers.Max_Journal_Replay_Items
      then
         Status := Journal_Invalid_Limit;
         return;
      end if;

      Stabbypossum_Local_Delivery_State.Activation (State_Target (Target), Active);
      if Active = Stabbypossum_Local_Delivery_State.State_Activation_Invalid then
         Status := Journal_Replay_Corrupt;
         return;
      elsif Active /= Stabbypossum_Local_Delivery_State.State_Active then
         Status := Journal_Replay_IO_Error;
         return;
      end if;
      declare
         Gate : constant Gate_Index := Gate_For (Target);
         Outcome : Pending_Settlement;
      begin
         Timeline_Gates (Gate).Lock;
         Settle_Pending (Target, Outcome);
         Timeline_Gates (Gate).Unlock;
         case Outcome is
            when Pending_Corrupt =>
               Status := Journal_Replay_Corrupt;
               return;
            when Pending_IO_Error =>
               Status := Journal_Replay_IO_Error;
               return;
            when Pending_None | Pending_Completed | Pending_Rolled_Back =>
               null;
         end case;
      end;

      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), Root)
      is
         when Stabbypossum_FS.Probe_Missing =>
            Status := Journal_Empty;
            return;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Status := Journal_Replay_IO_Error;
            return;
         when Stabbypossum_FS.Probe_Present =>
            null;
      end case;
      if not Stabbypossum_FS.Scan_Immediate_Files_Under
        (Root, Inspect_File'Access)
        or else not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
          (Root, Inspect_Directory'Access)
      then
         Status := Journal_Replay_IO_Error;
         return;
      elsif Corrupt then
         Status := Journal_Replay_Corrupt;
         return;
      end if;

      Has_More := Natural (Candidates.Length) > Limit;
      if Has_More then
         Candidates.Delete_Last;
      end if;
      if Candidates.Is_Empty then
         Status := Journal_Empty;
         return;
      end if;

      for Name of Candidates loop
         declare
            Mutation : Timeline_Mutation;
            Load     : Load_Status;
            Applied  : Apply_Status;
            Path     : constant String := Ada.Directories.Compose (Root, Name);
         begin
            Load_Journal_Mutation (Target, Path, Mutation, Load);
            if Load = Load_IO_Error or else Load = Load_Missing then
               Status := Journal_Replay_IO_Error;
               return;
            elsif Load /= Load_OK then
               Status := Journal_Replay_Corrupt;
               return;
            end if;
            Apply_Internal
              (Target, Mutation, Allow_View_Repair => True,
               Recovery_Depth => 0,
               Status => Applied);
            case Applied is
               when Mutation_Applied | Mutation_Replayed | Mutation_Stale =>
                  Processed := Processed + 1;
               when Journal_Not_Recovered | Journal_IO_Error |
                    Timeline_IO_Error =>
                  Status := Journal_Replay_IO_Error;
                  return;
               when Mutation_Conflict | Apply_Invalid_Target |
                    Apply_Invalid_Mutation | Journal_Corrupt |
                    Timeline_Corrupt =>
                  Status := Journal_Replay_Corrupt;
                  return;
            end case;
         end;
      end loop;
      Next_Cursor :=
        (Target_Timeline => Target.Timeline,
         Target_Owner    => Target.Owner,
         After_Record    => To_Unbounded_String (Candidates.Last_Element),
         Valid           => True);
      Status := Journal_Replayed;
      Stabbypossum_Log.Debug_XULF
        (Context => "local-delivery.journal",
         Event   => "replay",
         Reason  => "bounded-window-complete",
         File    => "src/storage/stabbypossum_local_delivery.adb",
         Line    => 1,
         Site    => "xulf-64887b72-33bb-4efe-bf79-ae94a7816bc7",
         Extra   =>
           Stabbypossum_Log.Field ("timeline", Timeline_Name (Target.Timeline))
           & Stabbypossum_Log.Field
             ("owner", (if To_String (Target.Owner) = ""
                        then "n/a" else To_String (Target.Owner)))
           & Stabbypossum_Log.Field ("limit", Limit)
           & Stabbypossum_Log.Field ("processed", Processed)
           & Stabbypossum_Log.Field ("has-more", Boolean'Image (Has_More))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "timeline,owner,limit,processed,has-more,retry");
   exception
      when others =>
         Next_Cursor := Null_Journal_Cursor;
         Has_More := False;
         Status := Journal_Replay_IO_Error;
   end Replay_Journal;

   procedure Validate_Timeline
     (Target      : Delivery_Target;
      Page_Count  : out Natural;
      Entry_Count : out Natural;
      Status      : out Validation_Status)
   is
      Current        : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Load           : Load_Status;
      Expected_ID    : Unbounded_String;
      Previous_Oldest : Unbounded_String;
      Seen_Page_IDs  : Text_Vectors.Vector;
      Seen_Entry_IDs : Text_Vectors.Vector;
      Seen_Entry_Keys : Text_Vectors.Vector;

      function Seen
        (Values : Text_Vectors.Vector;
         Value  : String) return Boolean
      is
      begin
         for Existing of Values loop
            if Existing = Value then
               return True;
            end if;
         end loop;
         return False;
      end Seen;
   begin
      Page_Count := 0;
      Entry_Count := 0;
      if not Is_Valid (Target) then
         Status := Validation_Invalid_Target;
         return;
      end if;

      Load_Page_File
        (Target, Head_Path (Target), "", Current, Load);
      case Load is
         when Load_Missing =>
            Status := Timeline_Empty;
            return;
         when Load_Invalid =>
            Status := Validation_Corrupt;
            return;
         when Load_IO_Error =>
            Status := Validation_IO_Error;
            return;
         when Load_OK =>
            null;
      end case;

      for Hop in 1 .. Maximum_Page_Hops loop
         declare
            Page_ID   : constant String := String_Field (Current, "page_id");
            Newest    : constant String := String_Field (Current, "newest_key");
            Oldest    : constant String := String_Field (Current, "oldest_key");
            Next_ID   : constant String := String_Field (Current, "next_page");
            Items     : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Current, "items");
         begin
            if (To_String (Expected_ID) /= ""
                and then Page_ID /= To_String (Expected_ID))
              or else Seen (Seen_Page_IDs, Page_ID)
              or else
                (To_String (Previous_Oldest) /= ""
                 and then Newest >= To_String (Previous_Oldest))
            then
               Status := Validation_Corrupt;
               return;
            end if;

            Seen_Page_IDs.Append (Page_ID);
            Page_Count := Page_Count + 1;
            for Index in 1 .. Length (Items) loop
               declare
                  Item     : constant Stabbypossum_JSON.Value := Get (Items, Index);
                  Entry_ID : constant String := String_Field (Item, "entry_id");
                  Entry_Key : constant String := String_Field (Item, "entry_key");
               begin
                  if Seen (Seen_Entry_IDs, Entry_ID)
                    or else Seen (Seen_Entry_Keys, Entry_Key)
                  then
                     Status := Validation_Corrupt;
                     return;
                  end if;
                  Seen_Entry_IDs.Append (Entry_ID);
                  Seen_Entry_Keys.Append (Entry_Key);
                  Entry_Count := Entry_Count + 1;
               end;
            end loop;

            if Next_ID = "" then
               Status := Timeline_Valid;
               return;
            elsif Hop = Maximum_Page_Hops then
               Status := Validation_Bound_Exceeded;
               return;
            end if;

            Previous_Oldest := To_Unbounded_String (Oldest);
            Expected_ID := To_Unbounded_String (Next_ID);
            Load_Page_File
              (Target,
               Page_Path (Target, Next_ID),
               Next_ID,
               Current,
               Load);
            case Load is
               when Load_Missing | Load_Invalid =>
                  Status := Validation_Corrupt;
                  return;
               when Load_IO_Error =>
                  Status := Validation_IO_Error;
                  return;
               when Load_OK =>
                  null;
            end case;
         end;
      end loop;

      Status := Validation_Bound_Exceeded;
   exception
      when others =>
         Page_Count := 0;
         Entry_Count := 0;
         Status := Validation_IO_Error;
   end Validate_Timeline;

   procedure Recover_Timeline
     (Target            : Delivery_Target;
      Page_Count        : out Natural;
      Entry_Count       : out Natural;
      Artifacts_Removed : out Natural;
      Status            : out Recovery_Status)
   is
      Gate             : constant Gate_Index := Gate_For (Target);
      Locked           : Boolean := False;
      Validation       : Validation_Status;
      Root_Path        : Unbounded_String;
      Pages_Path       : Unbounded_String;
      Head             : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Head_Load        : Load_Status := Load_Missing;
      Head_ID          : Unbounded_String;
      Head_Encoded     : Unbounded_String;
      Reachable_Pages  : Text_Vectors.Vector;
      Delete_Paths     : Text_Vectors.Vector;
      Ambiguous        : Boolean := False;
      Enumeration_IO   : Boolean := False;
      Watermark        : Unbounded_String;
      Watermark_Load   : Watermark_Load_Status;

      function Seen (Values : Text_Vectors.Vector; Value : String)
        return Boolean
      is
      begin
         for Existing of Values loop
            if Existing = Value then
               return True;
            end if;
         end loop;
         return False;
      end Seen;

      procedure Inspect_Root_File (Path : String) is
         Name : constant String := Ada.Directories.Simple_Name (Path);
         Kind : constant Stabbypossum_Local_Delivery_Helpers.Recovery_File_Kind :=
           Stabbypossum_Local_Delivery_Helpers.Classify_Recovery_File
             (Name, In_Pages => False);
      begin
         case Kind is
            when Stabbypossum_Local_Delivery_Helpers.Recovery_Head =>
               null;
            when Stabbypossum_Local_Delivery_Helpers.Recovery_Watermark =>
               if Target.Timeline /= Notifications_Timeline then
                  Ambiguous := True;
               end if;
            when Stabbypossum_Local_Delivery_Helpers.Recovery_Temporary =>
               Delete_Paths.Append (Path);
            when Stabbypossum_Local_Delivery_Helpers.Recovery_Page
               | Stabbypossum_Local_Delivery_Helpers.Recovery_Unknown =>
               Ambiguous := True;
         end case;
      end Inspect_Root_File;

      procedure Inspect_Root_Directory (Path : String) is
      begin
         if Ada.Directories.Simple_Name (Path) /= "pages" then
            Ambiguous := True;
         end if;
      end Inspect_Root_Directory;

      procedure Inspect_Page_Directory (Path : String) is
         pragma Unreferenced (Path);
      begin
         Ambiguous := True;
      end Inspect_Page_Directory;

      procedure Inspect_Page_File (Path : String) is
         Name : constant String := Ada.Directories.Simple_Name (Path);
         Kind : constant Stabbypossum_Local_Delivery_Helpers.Recovery_File_Kind :=
           Stabbypossum_Local_Delivery_Helpers.Classify_Recovery_File
             (Name, In_Pages => True);
      begin
         case Kind is
            when Stabbypossum_Local_Delivery_Helpers.Recovery_Temporary =>
               Delete_Paths.Append (Path);
            when Stabbypossum_Local_Delivery_Helpers.Recovery_Page =>
               declare
                  Page_ID : constant String :=
                    Name (Name'First + 5 .. Name'Last - 5);
               begin
                  if Seen (Reachable_Pages, Page_ID) then
                     null;
                  elsif Page_ID = To_String (Head_ID) then
                     declare
                        Candidate : Stabbypossum_JSON.Value;
                        Load      : Load_Status;
                     begin
                        Load_Page_File
                          (Target, Path, Page_ID, Candidate, Load);
                        if Load = Load_IO_Error then
                           Enumeration_IO := True;
                        elsif Load /= Load_OK
                          or else Write (Candidate) /=
                            To_String (Head_Encoded)
                        then
                           Ambiguous := True;
                        else
                           --  Crash between archive publication and head
                           --  replacement: the exact logical head archive is
                           --  redundant and can be retired safely.
                           Delete_Paths.Append (Path);
                        end if;
                     end;
                  else
                     --  A valid page outside the head-rooted chain is not
                     --  guessed into visibility and is not deleted.
                     Ambiguous := True;
                  end if;
               end;
            when Stabbypossum_Local_Delivery_Helpers.Recovery_Head
               | Stabbypossum_Local_Delivery_Helpers.Recovery_Watermark
               | Stabbypossum_Local_Delivery_Helpers.Recovery_Unknown =>
               Ambiguous := True;
         end case;
      end Inspect_Page_File;

      procedure Finish (Result : Recovery_Status) is
      begin
         if Locked then
            Timeline_Gates (Gate).Unlock;
            Locked := False;
         end if;
         Status := Result;
         Stabbypossum_Log.Debug_XULF
           (Context => "local.delivery.recovery",
            Event   => "complete",
            Reason  => "timeline-recovery-result",
            File    => "src/storage/stabbypossum_local_delivery.adb",
            Line    => 1,
            Site    => "xulf-e42da892-c53e-4b84-a02c-92c8ac9728d4",
            Extra   =>
              Stabbypossum_Log.Field ("action", "recover-timeline")
              & Stabbypossum_Log.Field
                ("timeline", Timeline_Name (Target.Timeline))
              & Stabbypossum_Log.Field ("owner", To_String (Target.Owner))
              & Stabbypossum_Log.Field
                ("result", Recovery_Status'Image (Result))
              & Stabbypossum_Log.Field ("page-count", Page_Count)
              & Stabbypossum_Log.Field ("entry-count", Entry_Count)
              & Stabbypossum_Log.Field
                ("artifacts-removed", Artifacts_Removed)
              & Stabbypossum_Log.Field
                ("retry",
                 (if Result = Recovery_IO_Error then "true" else "false")),
            Required_Fields =>
              "action,timeline,owner,result,page-count,entry-count,"
              & "artifacts-removed,retry");
      end Finish;
   begin
      Page_Count := 0;
      Entry_Count := 0;
      Artifacts_Removed := 0;
      if not Is_Valid (Target) then
         Status := Recovery_Invalid_Target;
         return;
      end if;

      Timeline_Gates (Gate).Lock;
      Locked := True;
      Validate_Timeline (Target, Page_Count, Entry_Count, Validation);
      case Validation is
         when Validation_Invalid_Target =>
            Finish (Recovery_Invalid_Target);
            return;
         when Validation_Corrupt =>
            Finish (Recovery_Corrupt);
            return;
         when Validation_IO_Error =>
            Finish (Recovery_IO_Error);
            return;
         when Validation_Bound_Exceeded =>
            Finish (Recovery_Bound_Exceeded);
            return;
         when Timeline_Valid | Timeline_Empty =>
            null;
      end case;

      if Target.Timeline = Notifications_Timeline then
         Load_Watermark (Target, Watermark, Watermark_Load);
         if Watermark_Load = Watermark_Invalid then
            Finish (Recovery_Corrupt);
            return;
         elsif Watermark_Load = Watermark_IO_Error then
            Finish (Recovery_IO_Error);
            return;
         end if;
      end if;

      Root_Path := To_Unbounded_String (Timeline_Root (Target));
      Pages_Path := To_Unbounded_String
        (Ada.Directories.Compose (To_String (Root_Path), "pages"));
      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), To_String (Root_Path))
      is
         when Stabbypossum_FS.Probe_Missing =>
            Finish (Recovery_Empty);
            return;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Finish (Recovery_IO_Error);
            return;
         when Stabbypossum_FS.Probe_Present =>
            null;
      end case;

      if Validation = Timeline_Valid then
         Load_Page_File
           (Target, Head_Path (Target), "", Head, Head_Load);
         if Head_Load /= Load_OK then
            Finish
              (if Head_Load = Load_IO_Error
               then Recovery_IO_Error else Recovery_Corrupt);
            return;
         end if;
         Head_ID := To_Unbounded_String (String_Field (Head, "page_id"));
         Head_Encoded := To_Unbounded_String (Write (Head));
         declare
            Current : Stabbypossum_JSON.Value := Head;
         begin
            for Hop in 1 .. Maximum_Page_Hops loop
               declare
                  Next_ID : constant String :=
                    String_Field (Current, "next_page");
                  Load    : Load_Status;
               begin
                  exit when Next_ID = "";
                  Reachable_Pages.Append (Next_ID);
                  Load_Page_File
                    (Target, Page_Path (Target, Next_ID), Next_ID,
                     Current, Load);
                  if Load /= Load_OK then
                     Finish
                       (if Load = Load_IO_Error
                        then Recovery_IO_Error else Recovery_Corrupt);
                     return;
                  end if;
                  if Hop = Maximum_Page_Hops then
                     Finish (Recovery_Bound_Exceeded);
                     return;
                  end if;
               end;
            end loop;
         end;
      end if;

      if not Stabbypossum_FS.Scan_Immediate_Files_Under
        (To_String (Root_Path), Inspect_Root_File'Access)
        or else not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
          (To_String (Root_Path), Inspect_Root_Directory'Access)
      then
         Finish (Recovery_IO_Error);
         return;
      end if;
      case Stabbypossum_FS.Probe_Path_Under
        (To_String (Target.Storage_Root), To_String (Pages_Path))
      is
         when Stabbypossum_FS.Probe_Missing =>
            null;
         when Stabbypossum_FS.Probe_Indeterminate =>
            Finish (Recovery_IO_Error);
            return;
         when Stabbypossum_FS.Probe_Present =>
            if not Stabbypossum_FS.Scan_Immediate_Files_Under
              (To_String (Pages_Path), Inspect_Page_File'Access)
              or else not Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
                (To_String (Pages_Path), Inspect_Page_Directory'Access)
            then
               Finish (Recovery_IO_Error);
               return;
            end if;
      end case;

      if Enumeration_IO then
         Finish (Recovery_IO_Error);
         return;
      elsif Ambiguous then
         Finish (Recovery_Corrupt);
         return;
      end if;

      for Path of Delete_Paths loop
         if not Stabbypossum_FS.Durable_Delete_Storage_File_Under
           (To_String (Target.Storage_Root), Path)
         then
            Finish (Recovery_IO_Error);
            return;
         end if;
         Artifacts_Removed := Artifacts_Removed + 1;
      end loop;

      Finish
        (if Validation = Timeline_Empty
         then Recovery_Empty else Recovery_Ready);
   exception
      when others =>
         if Locked then
            Timeline_Gates (Gate).Unlock;
         end if;
         Status := Recovery_IO_Error;
   end Recover_Timeline;

end Stabbypossum_Local_Delivery;
