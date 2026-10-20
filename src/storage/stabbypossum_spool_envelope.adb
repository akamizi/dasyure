with Ada.Exceptions;
with Interfaces;


with Stabbypossum_Log;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_JSON_Boundary;
with Stabbypossum_JSON_Helpers;

package body Stabbypossum_Spool_Envelope is
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;

   function Schema_Field (Object : Stabbypossum_JSON.Value) return Natural is
     (Stabbypossum_JSON.Natural_Field (Object, "schema"));

   function Copy_Request (Source : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value is
      Result : Stabbypossum_JSON.Value := Create_Object;

      procedure Copy_Field (Name : String; Value : Stabbypossum_JSON.Value) is
      begin
         if not Stabbypossum_Spool_Envelope_Helpers.Is_Forbidden_Request_Field
           (Name)
         then
            Result := With_Field (Result, Name, Value);
         end if;
      end Copy_Field;
   begin
      if Stabbypossum_JSON.Kind (Source) = Object_Value then
         Iterate (Source, Copy_Field'Access);
      end if;
      return Result;
   end Copy_Request;

   function Sanitized_Item
     (Source : Stabbypossum_JSON.Value;
      Job_Kind : Stabbypossum_Spool_Envelope_Helpers.Job_Kind) return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Create_Object;

      procedure Copy_Field (Name : String; Value : Stabbypossum_JSON.Value) is
      begin
         if Stabbypossum_Spool_Envelope_Helpers.Is_Forbidden_Top_Level_Field
           (Job_Kind, Name)
         then
            return;
         end if;

         if Job_Kind = Stabbypossum_Spool_Envelope_Helpers.Input_Job
           and then Name = "req"
         then
            Result := With_Field (Result, Name, Copy_Request (Value));
         else
            Result := With_Field (Result, Name, Value);
         end if;
      end Copy_Field;
   begin
      Iterate (Source, Copy_Field'Access);
      return Result;
   end Sanitized_Item;

   function Contains_Secret_Material
     (Item     : Stabbypossum_JSON.Value;
      Job_Kind : Stabbypossum_Spool_Envelope_Helpers.Job_Kind) return Boolean
   is
      Found : Boolean := False;

      procedure Check_Request_Field (Name : String; Value : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Value);
      begin
         if Stabbypossum_Spool_Envelope_Helpers.Is_Forbidden_Request_Field
           (Name)
         then
            Found := True;
         end if;
      end Check_Request_Field;

      procedure Check_Field (Name : String; Value : Stabbypossum_JSON.Value) is
      begin
         if Stabbypossum_Spool_Envelope_Helpers.Is_Forbidden_Top_Level_Field
           (Job_Kind, Name)
         then
            Found := True;
         elsif Job_Kind = Stabbypossum_Spool_Envelope_Helpers.Input_Job
           and then Name = "req"
           and then Stabbypossum_JSON.Kind (Value) = Object_Value
         then
            Iterate (Value, Check_Request_Field'Access);
         end if;
      end Check_Field;
   begin
      if Stabbypossum_JSON.Kind (Item) /= Object_Value then
         return True;
      end if;
      Iterate (Item, Check_Field'Access);
      return Found;
   end Contains_Secret_Material;

   procedure Encode
     (Legacy_Item     : Stabbypossum_JSON.Value;
      Scope           : Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;
      UID             : String;
      Verified_Key_ID : String;
      Payload         : out Ada.Strings.Unbounded.Unbounded_String;
      Status          : out Envelope_Status)
   is
      Type_Name : constant String := String_Field (Legacy_Item, "type");
      Job_Kind : constant Stabbypossum_Spool_Envelope_Helpers.Job_Kind :=
        Stabbypossum_Spool_Envelope_Helpers.Parse_Kind (Type_Name);
   begin
      Payload := Null_Unbounded_String;

      if Stabbypossum_JSON.Kind (Legacy_Item) /= Object_Value then
         Status := Invalid_JSON;
         return;
      end if;

      if Job_Kind = Stabbypossum_Spool_Envelope_Helpers.Unknown_Job then
         Status := Unknown_Kind;
         return;
      end if;

      if not Stabbypossum_Spool_Envelope_Helpers.Envelope_Input_Valid
        (Scope, Job_Kind, UID'Length, Verified_Key_ID'Length)
      then
         Status :=
           (if Scope = Stabbypossum_Spool_Envelope_Helpers.Unknown_Scope
                or else not Stabbypossum_Spool_Envelope_Helpers.Scope_Allows_Kind
                  (Scope, Job_Kind)
            then Invalid_Scope
            elsif Stabbypossum_Spool_Envelope_Helpers.Requires_User_Reference
                 (Job_Kind, Scope)
              and then UID = ""
            then Missing_User_Reference
            elsif not Stabbypossum_Spool_Envelope_Helpers.Requires_User_Reference
              (Job_Kind, Scope)
              and then UID /= ""
            then Invalid_Scope
            else Unverified_Input);
         return;
      end if;

      declare
         Data : constant Stabbypossum_JSON.Value := Sanitized_Item (Legacy_Item, Job_Kind);
         Root : Stabbypossum_JSON.Value := Create_Object;
         Check : Stabbypossum_JSON_Helpers.JSON_Check_Result;
      begin
         if Contains_Secret_Material (Data, Job_Kind) then
            Status := Secret_Material_Rejected;
            return;
         end if;

         Root := With_Field
           (Root, "schema", Create
              (Interfaces.Integer_64 (Stabbypossum_Spool_Helpers.Current_Schema_Version)));
         Root := With_Field
           (Root, "scope", Create (Stabbypossum_Spool_Envelope_Helpers.Scope_Name (Scope)));
         Root := With_Field
           (Root, "kind", Create (Stabbypossum_Spool_Envelope_Helpers.Kind_Name (Job_Kind)));
         Root := With_Field (Root, "uid", Create (UID));
         Root := With_Field (Root, "verified_key_id", Create (Verified_Key_ID));
         Root := With_Field (Root, "data", Data);
         Check := Stabbypossum_JSON_Boundary.Marshal_Object (Root, Payload);
         Status := (if Stabbypossum_JSON_Helpers.JSON_Accepted (Check)
                    then Envelope_OK else Invalid_JSON);
      end;
   exception
      when Error : others =>
         Payload := Null_Unbounded_String;
         Status := Invalid_JSON;
         Stabbypossum_Log.Error_XULF
           (Context => "spool.envelope",
            Event   => "encode-failed",
            Reason  => "exception",
            File    => "src/storage/stabbypossum_spool_envelope.adb",
            Line    => 196,
            Site    => "xulf-81afe832-83ba-45b8-b795-3221217487a0",
            Extra   =>
              Stabbypossum_Log.Field ("action", "encode")
              & Stabbypossum_Log.Field ("kind", Type_Name)
              & Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,kind,uid,exception,retry");
   end Encode;

   procedure Decode
     (Payload  : String;
      Envelope : out Decoded_Envelope;
      Status   : out Envelope_Status)
   is
      Root : Stabbypossum_JSON.Value := Create_Null;
   begin
      Envelope :=
        (Queue_Scope => Stabbypossum_Spool_Envelope_Helpers.Unknown_Scope,
         Job_Kind    => Stabbypossum_Spool_Envelope_Helpers.Unknown_Job,
         User_ID     => Null_Unbounded_String,
         Verified_Key => Null_Unbounded_String,
         Item        => Create_Null,
         Valid       => False);

      begin
         Root := Read (Payload);
      exception
         when others =>
            Status := Invalid_JSON;
            return;
      end;

      if Stabbypossum_JSON.Kind (Root) /= Object_Value then
         Status := Invalid_JSON;
         return;
      end if;

      if Schema_Field (Root) /= Stabbypossum_Spool_Helpers.Current_Schema_Version
      then
         Status := Invalid_Schema;
         return;
      end if;

      declare
         Scope_Name : constant String := String_Field (Root, "scope");
         Queue_Scope : constant Stabbypossum_Spool_Envelope_Helpers.Queue_Scope :=
           Stabbypossum_Spool_Envelope_Helpers.Parse_Scope (Scope_Name);
         Type_Name : constant String := String_Field (Root, "kind");
         Job_Kind : constant Stabbypossum_Spool_Envelope_Helpers.Job_Kind :=
           Stabbypossum_Spool_Envelope_Helpers.Parse_Kind (Type_Name);
         User_ID : constant String := String_Field (Root, "uid");
         Verified : constant String := String_Field (Root, "verified_key_id");
         Data : constant Stabbypossum_JSON.Value :=
           Field (Root, "data");
      begin
         if Queue_Scope = Stabbypossum_Spool_Envelope_Helpers.Unknown_Scope
         then
            Status := Invalid_Scope;
            return;
         elsif Job_Kind = Stabbypossum_Spool_Envelope_Helpers.Unknown_Job then
            Status := Unknown_Kind;
            return;
         elsif Stabbypossum_JSON.Kind (Data) /= Object_Value then
            Status := Invalid_JSON;
            return;
         elsif String_Field (Data, "type") /= Type_Name then
            Status := Kind_Mismatch;
            return;
         elsif not Stabbypossum_Spool_Envelope_Helpers.Envelope_Input_Valid
           (Queue_Scope, Job_Kind, User_ID'Length, Verified'Length)
         then
            Status :=
              (if not Stabbypossum_Spool_Envelope_Helpers.Scope_Allows_Kind
                    (Queue_Scope, Job_Kind)
               then Invalid_Scope
               elsif Stabbypossum_Spool_Envelope_Helpers.Requires_User_Reference
                    (Job_Kind, Queue_Scope)
                 and then User_ID = ""
               then Missing_User_Reference
               elsif not Stabbypossum_Spool_Envelope_Helpers.Requires_User_Reference
                 (Job_Kind, Queue_Scope)
                 and then User_ID /= ""
               then Invalid_Scope
               else Unverified_Input);
            return;
         elsif Contains_Secret_Material (Data, Job_Kind) then
            Status := Secret_Material_Rejected;
            return;
         end if;

         Envelope :=
           (Queue_Scope  => Queue_Scope,
            Job_Kind     => Job_Kind,
            User_ID      => To_Unbounded_String (User_ID),
            Verified_Key => To_Unbounded_String (Verified),
            Item         => Data,
            Valid        => True);
         Status := Envelope_OK;
      end;
   exception
      when Error : others =>
         Envelope.Valid := False;
         Status := Invalid_JSON;
         Stabbypossum_Log.Error_XULF
           (Context => "spool.envelope",
            Event   => "decode-failed",
            Reason  => "exception",
            File    => "src/storage/stabbypossum_spool_envelope.adb",
            Line    => 303,
            Site    => "xulf-65cf198c-ad87-44bf-a42a-50112cc5782e",
            Extra   =>
              Stabbypossum_Log.Field ("action", "decode")
              & Stabbypossum_Log.Field ("payload-bytes", Payload'Length)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,payload-bytes,exception,retry");
   end Decode;

   function Kind
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Job_Kind
   is
   begin
      return Envelope.Job_Kind;
   end Kind;

   function Scope
     (Envelope : Decoded_Envelope)
      return Stabbypossum_Spool_Envelope_Helpers.Queue_Scope
   is
   begin
      return Envelope.Queue_Scope;
   end Scope;

   function UID (Envelope : Decoded_Envelope) return String is
   begin
      return To_String (Envelope.User_ID);
   end UID;

   function Verified_Key_ID (Envelope : Decoded_Envelope) return String is
   begin
      return To_String (Envelope.Verified_Key);
   end Verified_Key_ID;

   function Legacy_Item
     (Envelope : Decoded_Envelope) return Stabbypossum_JSON.Value
   is
   begin
      return Envelope.Item;
   end Legacy_Item;

   function Is_Valid (Envelope : Decoded_Envelope) return Boolean is
   begin
      return Envelope.Valid;
   end Is_Valid;
end Stabbypossum_Spool_Envelope;
