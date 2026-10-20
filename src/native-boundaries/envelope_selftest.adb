with Ada.Text_IO;
with Ada.Strings.Unbounded;
with Interfaces;
with Stabbypossum_JSON;
with Stabbypossum_Spool_Envelope;
with Stabbypossum_Spool_Envelope_Helpers;

procedure Envelope_Selftest is
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;
   use Stabbypossum_Spool_Envelope;
   use Stabbypossum_Spool_Envelope_Helpers;
   use type Interfaces.Integer_64;
   use type Stabbypossum_JSON.Value_Kind;
   Payload : Unbounded_String;
   Status : Envelope_Status;
   Decoded : Decoded_Envelope;
   Count : Natural := 0;

   procedure Reject (Text : String; Expected : Envelope_Status) is
   begin
      Decode (Text, Decoded, Status);
      pragma Assert (Status = Expected and then not Is_Valid (Decoded));
   end Reject;
begin
   declare
      Object : Value := Read
        ("{""s"":""text"",""n"":-1,""huge"":9223372036854775807,""a"":[1],""b"":true}");
      Original : constant Value := Object;
   begin
      pragma Assert (String_Field (Object, "s") = "text");
      pragma Assert (String_Field (Object, "n", "fallback") = "fallback");
      pragma Assert (Natural_Field (Object, "n", 7) = 7);
      pragma Assert (Natural_Field (Object, "huge", 7) = 7);
      pragma Assert (Boolean_Field (Object, "b"));
      pragma Assert (Kind (Optional_Field (Object, "s")) = String_Value);
      pragma Assert (Kind (Optional_Field (Object, "absent")) = Null_Value);
      pragma Assert (Kind (Optional_Field (Create_Null, "absent")) = Null_Value);
      pragma Assert (Length (Array_Field (Object, "a")) = 1);
      pragma Assert (Length (Array_Field (Object, "s")) = 0);
      Set_Nullable_String (Object, "s", "");
      pragma Assert (Kind (Field (Object, "s")) = Null_Value);
      pragma Assert (String_Field (Original, "s") = "text");
      Set_Nullable_String (Object, "s", "updated");
      pragma Assert (String_Field (Object, "s") = "updated");
   end;
   declare
      Items : Value := Create_Array;
      Alias : constant Value := Items;
      Wrong : Value := Create_Object;
   begin
      Append (Items, Create ("first"));
      Append (Items, Items);
      pragma Assert (Length (Alias) = 0 and then Length (Items) = 2);
      pragma Assert (Get (Get (Items, 1)) = String'("first"));
      pragma Assert (Length (Get (Items, 2)) = 1);
      begin
         Append (Wrong, Items);
         raise Program_Error with "append accepted a non-array";
      exception
         when Wrong_Type => null;
      end;
      pragma Assert (Kind (Wrong) = Object_Value and then Length (Wrong) = 0);
   end;
   declare
      Object : Value := Read ("{""keep"":1,""drop"":2}");
      Alias : constant Value := Object;
      Parent : Value := Create_Object;
      Wrong : Value := Create_Null;
      Rejected : Boolean := False;
   begin
      Set_Field (Parent, "child", Object);
      Unset_Field (Object, "drop");
      pragma Assert (not Has_Field (Object, "drop"));
      pragma Assert (Integer_Field (Object, "keep") = 1);
      pragma Assert (Has_Field (Alias, "drop"));
      pragma Assert (Has_Field (Field (Parent, "child"), "drop"));
      Set_Field (Parent, "child", Object);
      pragma Assert (not Has_Field (Field (Parent, "child"), "drop"));
      Unset_Field (Object, "drop");
      pragma Assert (Write (Object) = "{""keep"":1}");
      Unset_Field (Object, "keep");
      pragma Assert (Write (Object) = "{}");
      Set_Field (Object, "", True);
      Unset_Field (Object, "");
      pragma Assert (Write (Object) = "{}");
      begin
         Unset_Field (Wrong, "field");
      exception
         when Wrong_Type => Rejected := True;
      end;
      pragma Assert (Rejected and then Stabbypossum_JSON.Kind (Wrong) = Null_Value);
   end;
   declare
      Object : Value := Read
        ("{""i"":42,""big"":9223372036854775807,""r"":1.25,""s"":""ü\u0000x"",""b"":true,""a"":[null,7]}");
      Items : constant Value := Get (Object, "a");
      Extracted : constant Value := Get (Items);
      Number : constant Value := Get (Extracted, 2);
      I : constant Integer := Get (Object, "i");
      L : constant Long_Integer := Get (Number);
      LL : constant Long_Long_Integer := Get (Object, "big");
      F : constant Float := Get (Object, "r");
      S : constant String := Get (Object, "s");
      U : constant Unbounded_String := Get (Object, "s");
      B : constant Boolean := Get (Object, "b");
      Missing : constant Value := Get (Object, "absent");
      Rejected : Boolean := False;
   begin
      pragma Assert (I = 42 and then L = 7 and then LL = Long_Long_Integer'Last);
      pragma Assert (F = 1.25 and then Get_Long_Float (Object, "r") = 1.25);
      pragma Assert (S = "ü" & ASCII.NUL & "x" and then To_String (U) = S and then B);
      pragma Assert (Stabbypossum_JSON.Kind (Object) = Object_Value);
      pragma Assert (Stabbypossum_JSON.Kind (Items) = Array_Value);
      pragma Assert (Stabbypossum_JSON.Kind (Missing) = Null_Value);
      pragma Assert (Stabbypossum_JSON.Kind (Number) = Integer_Value);
      pragma Assert (Stabbypossum_JSON.Kind (Field (Object, "r")) = Real_Value);
      pragma Assert (Stabbypossum_JSON.Kind (Field (Object, "s")) = String_Value);
      pragma Assert (Stabbypossum_JSON.Kind (Field (Object, "b")) = Boolean_Value);
      begin
         declare
            Bad : constant Integer := Get (Object, "s");
         begin
            pragma Unreferenced (Bad);
         end;
      exception
         when Wrong_Type => Rejected := True;
      end;
      pragma Assert (Rejected);
      Rejected := False;
      begin
         declare
            Bad : constant Integer := Get (Object, "big");
         begin
            pragma Unreferenced (Bad);
         end;
      exception
         when Constraint_Error => Rejected := True;
      end;
      pragma Assert (Rejected);
      Rejected := False;
      begin
         declare
            Bad : constant Value := Get (Object);
         begin
            pragma Unreferenced (Bad);
         end;
      exception
         when Wrong_Type => Rejected := True;
      end;
      pragma Assert (Rejected);
      Rejected := False;
      begin
         declare
            Bad : constant Value := Get (Items, 3);
         begin
            pragma Unreferenced (Bad);
         end;
      exception
         when Constraint_Error => Rejected := True;
      end;
      pragma Assert (Rejected);
      Object := Create_Null;
      pragma Assert (Integer'(Get (Number)) = 7);
   end;
   declare
      Parent : Value := Create_Object;
      Child : Value := Create_Object;
      Alias : Value;
   begin
      Set_Field (Child, "text", "before");
      Set_Field (Parent, "child", Child);
      Alias := Parent;
      Set_Field (Child, "text", "after");
      pragma Assert (String_Field (Field (Parent, "child"), "text") = "before");
      Set_Field (Parent, "child", Child);
      pragma Assert (String_Field (Field (Parent, "child"), "text") = "after");
      pragma Assert (String_Field (Field (Alias, "child"), "text") = "before");
      Set_Field (Parent, "integer", 42);
      Set_Field (Parent, "real", Long_Float'(1.25));
      Set_Field (Parent, "boolean", True);
      pragma Assert (Integer_Field (Parent, "integer") = 42);
      pragma Assert (As_Real (Field (Parent, "real")) = 1.25);
      pragma Assert (Boolean_Field (Parent, "boolean"));
      declare
         Before : constant String := Write (Parent);
         Rejected : Boolean := False;
      begin
         begin
            Set_Field (Parent, "bad", String'(1 => Character'Val (255)));
         exception
            when Stabbypossum_JSON.Invalid_JSON => Rejected := True;
         end;
         pragma Assert (Rejected and then Write (Parent) = Before);
      end;
      Set_Field (Parent, "snapshot", Parent);
      pragma Assert (not Has_Field (Field (Parent, "snapshot"), "snapshot"));
   end;
   declare
      Item : constant Value := Read
        ("{""n"":9223372036854775807,""s"":""hello"",""b"":false}");
   begin
      pragma Assert (Is_Integer_Field (Item, "n"));
      pragma Assert (Integer_64_Field (Item, "n") = Interfaces.Integer_64'Last);
      pragma Assert (Integer_64_Field (Item, "missing") = -1);
      pragma Assert (Is_String_Field (Item, "s"));
      pragma Assert (Is_Boolean_Field (Item, "b"));
      pragma Assert (not Is_Integer_Field (Item, "s"));
      pragma Assert (not Is_String_Field (Create_Null, "s"));
      pragma Assert (Write (Read (Write (Item))) = Write (Item));
      pragma Assert (Write (Object_Field (Item, "missing")) = "{}");
   end;
   for Scope in Global_Scope .. User_Scope loop
      for Job in Input_Job .. Local_Delivery_Job loop
         if Scope_Allows_Kind (Scope, Job) then
            declare
               User : constant String :=
                 (if Requires_User_Reference (Job, Scope) then "uriel" else "");
               Item : Value := With_Field (Create_Object, "type", Create (Kind_Name (Job)));
            begin
               Item := With_Field (Item, "text", Create ("quotes "" and UTF8: ü"));
               Item := With_Field (Item, "retries", Create ("removed"));
               if Job = Output_Job then
                  Item := With_Field (Item, "seckey", Create ("secret"));
               elsif Job = Input_Job then
                  Item := With_Field (Item, "req", Read
                    ("{""host"":""example.org"",""authorization"":""secret""}"));
               end if;
               Encode (Item, Scope, User, "https://example.org/key", Payload, Status);
               pragma Assert (Status = Envelope_OK);
               Decode (To_String (Payload), Decoded, Status);
               pragma Assert (Status = Envelope_OK and then Is_Valid (Decoded));
               pragma Assert (Stabbypossum_Spool_Envelope.Kind (Decoded) = Job);
               pragma Assert (UID (Decoded) = User);
               pragma Assert (not Has_Field (Legacy_Item (Decoded), "retries"));
               if Job = Output_Job then
                  pragma Assert (not Has_Field (Legacy_Item (Decoded), "seckey"));
               elsif Job = Input_Job then
                  pragma Assert (not Has_Field (Field (Legacy_Item (Decoded), "req"), "authorization"));
                  pragma Assert (String_Field (Field (Legacy_Item (Decoded), "req"), "host") = "example.org");
               end if;
               Count := Count + 1;
            end;
         end if;
      end loop;
   end loop;
   Encode (Read ("{""type"":""input""}"), User_Scope, "uriel", "", Payload, Status);
   pragma Assert (Status = Unverified_Input and then Length (Payload) = 0);
   Reject ("[]", Stabbypossum_Spool_Envelope.Invalid_JSON);
   Reject ("{""schema"":1,""schema"":1}", Stabbypossum_Spool_Envelope.Invalid_JSON);
   Reject ("{""schema"":999}", Invalid_Schema);
   Reject ("{""schema"":1,""scope"":""global"",""kind"":""email"",""data"":{""type"":""input""}}", Kind_Mismatch);
   Reject ("{""schema"":1,""scope"":""global"",""kind"":""email"",""data"":{""type"":""email"",""retries"":1}}", Secret_Material_Rejected);
   Ada.Text_IO.Put_Line ("PASS: native envelope roundtrips" & Count'Image & " and rejection guards");
end Envelope_Selftest;
