with Ada.Text_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Stabbypossum_JSON_Boundary; use Stabbypossum_JSON_Boundary;
with Stabbypossum_JSON_Helpers; use Stabbypossum_JSON_Helpers;
with Stabbypossum_JSON;
with Interfaces;
with Stabbypossum_ActivityPub_Boundary;
with Stabbypossum_ActivityPub_Helpers;
procedure Boundary_Selftest is
   use type Stabbypossum_JSON.Parse_Result;
   Value : Unbounded_String := To_Unbounded_String ("old data");
   Check : JSON_Check_Result;
   function Encoded (Item : Stabbypossum_JSON.Value) return String is
      Buffer : String (11 .. 2_058);
      Count : Natural;
      Status : Stabbypossum_JSON.Parse_Result;
   begin
      Stabbypossum_JSON.Serialize (Item, Buffer, Count, Status);
      pragma Assert (Status = Stabbypossum_JSON.Parse_OK);
      return Buffer (Buffer'First .. Buffer'First + Count - 1);
   end Encoded;
begin
   declare
      Result : Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Result;
      Object : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.With_Field
        (Stabbypossum_JSON.Create_Object, "type", Stabbypossum_JSON.Create ("Note"));
   begin
      Result := Stabbypossum_ActivityPub_Boundary.Marshal_Object (Object, "fixture", Value);
      pragma Assert (Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Accepted (Result));
      pragma Assert (To_String (Value) = "{""type"":""Note""}");
      Result := Stabbypossum_ActivityPub_Boundary.Marshal_Object
        (Stabbypossum_JSON.Create_Array, "fixture", Value);
      pragma Assert (not Stabbypossum_ActivityPub_Helpers.ActivityPub_Marshal_Accepted (Result));
      pragma Assert (Length (Value) = 0);
   end;
   declare
      Original : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
      Kept : Stabbypossum_JSON.Value;
      Count : Natural := 0;
      procedure Visit (Name : String; Data : Stabbypossum_JSON.Value) is
      begin
         Count := Count + 1;
         pragma Assert (Name = (if Count = 1 then "first" else "second"));
         pragma Assert (Stabbypossum_JSON.As_String (Data) = Name);
         -- Replace the caller's handle during traversal; the iterator must
         -- keep the original document and the retained child alive.
         Original := Stabbypossum_JSON.Create_Null;
         Kept := Data;
      end Visit;
      Callback_Error : exception;
      procedure Stop (Name : String; Data : Stabbypossum_JSON.Value) is
         pragma Unreferenced (Name, Data);
      begin
         raise Callback_Error;
      end Stop;
   begin
      pragma Assert (Encoded (Original) = "{}");
      pragma Assert (Encoded (Stabbypossum_JSON.Create_Array) = "[]");
      pragma Assert (Encoded (Stabbypossum_JSON.Create_Null) = "null");
      pragma Assert (Encoded (Stabbypossum_JSON.Create (True)) = "true");
      pragma Assert (Encoded (Stabbypossum_JSON.Create (False)) = "false");
      pragma Assert (Encoded (Stabbypossum_JSON.Create (Long_Float'(1.5))) = "1.5");
      pragma Assert (Encoded (Stabbypossum_JSON.Create (Interfaces.Integer_64'First))
                     = "-9223372036854775808");
      pragma Assert (Encoded (Stabbypossum_JSON.Create (Interfaces.Integer_64'Last))
                     = "9223372036854775807");
      pragma Assert (Encoded (Stabbypossum_JSON.Create ("a" & ASCII.NUL & "b"))
                     = """a\u0000b""");
      pragma Assert (Encoded (Stabbypossum_JSON.Create ("")) = """""");
      Stabbypossum_JSON.Iterate (Original, Visit'Access);
      pragma Assert (Count = 0);
      Original := Stabbypossum_JSON.With_Field
        (Original, "first", Stabbypossum_JSON.Create ("first"));
      Original := Stabbypossum_JSON.With_Field
        (Original, "second", Stabbypossum_JSON.Create ("second"));
      begin
         Stabbypossum_JSON.Iterate (Original, Stop'Access);
         raise Program_Error with "callback exception swallowed";
      exception
         when Callback_Error => null;
      end;
      Stabbypossum_JSON.Iterate (Original, Visit'Access);
      pragma Assert (Count = 2 and Encoded (Original) = "null");
      pragma Assert (Stabbypossum_JSON.As_String (Kept) = "second");
      begin
         Original := Stabbypossum_JSON.Create ([1 => Character'Val (255)]);
         raise Program_Error with "invalid UTF-8 constructor accepted";
      exception
         when Stabbypossum_JSON.Invalid_JSON => null;
      end;
      begin
         Original := Stabbypossum_JSON.Create ("hello", Budget => 1);
         raise Program_Error with "constructor budget not enforced";
      exception
         when Stabbypossum_JSON.Resource_Limit => null;
      end;
      pragma Assert (Encoded (Original) = "null");
   end;
   declare
      Original : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Read ("{""a"":1}");
      Changed : Stabbypossum_JSON.Value := Stabbypossum_JSON.With_Field
        (Original, "b", Stabbypossum_JSON.Read ("[true,null]"));
      Child : Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Changed, "b");
      Tiny : String (7 .. 8);
      Empty : String (1 .. 0);
      Count : Natural;
      Status : Stabbypossum_JSON.Parse_Result;
   begin
      pragma Assert (Encoded (Original) = "{""a"":1}");
      pragma Assert (Encoded (Changed) = "{""a"":1,""b"":[true,null]}");
      Changed := Stabbypossum_JSON.Without_Field (Changed, "a");
      Changed := Stabbypossum_JSON.Without_Field (Changed, "absent");
      pragma Assert (Encoded (Changed) = "{""b"":[true,null]}");
      Changed := Stabbypossum_JSON.Read ("null");
      pragma Assert (Encoded (Changed) = "null");
      pragma Assert (Encoded (Child) = "[true,null]");
      Child := Stabbypossum_JSON.With_Element (Child, Original);
      pragma Assert (Encoded (Child) = "[true,null,{""a"":1}]");
      Stabbypossum_JSON.Serialize (Child, Tiny, Count, Status);
      pragma Assert (Status /= Stabbypossum_JSON.Parse_OK and Count = 0);
      pragma Assert (Tiny = [Tiny'Range => Character'Val (0)]);
      Stabbypossum_JSON.Serialize (Child, Empty, Count, Status);
      pragma Assert (Status /= Stabbypossum_JSON.Parse_OK and Count = 0);
      begin
         Changed := Stabbypossum_JSON.With_Field (Original, "z", Child, Budget => 1);
         raise Program_Error with "allocation limit not enforced";
      exception
         when Stabbypossum_JSON.Resource_Limit => null;
      end;
      pragma Assert (Encoded (Original) = "{""a"":1}");
      pragma Assert (Encoded (Changed) = "null");
      begin
         Changed := Stabbypossum_JSON.With_Field
           (Original, [1 => Character'Val (255)], Child);
         raise Program_Error with "invalid UTF-8 field accepted";
      exception
         when Stabbypossum_JSON.Invalid_JSON => null;
      end;
      begin
         Changed := Stabbypossum_JSON.With_Element (Original, Child);
         raise Program_Error with "append to object accepted";
      exception
         when Stabbypossum_JSON.Wrong_Type => null;
      end;
      for I in 1 .. 300 loop
         pragma Assert (Encoded (Child) = "[true,null,{""a"":1}]");
      end loop;
      declare
         Deep : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Read
           ([1 .. 64 => '['] & "0" & [1 .. 64 => ']']);
      begin
         Changed := Stabbypossum_JSON.With_Field (Original, "deep", Deep);
         raise Program_Error with "combined nesting limit not enforced";
      exception
         when Stabbypossum_JSON.Resource_Limit => null;
      end;
      pragma Assert (Encoded (Stabbypossum_JSON.Read ("9223372036854775807"))
        = "9223372036854775807");
      pragma Assert (Encoded (Stabbypossum_JSON.Read ("""a\u0000b""")) = """a\u0000b""");
   end;
   declare
      Shared : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Read
        ("{""payload"":[1,2,3],""original"":true}");
      protected Outcome is
         procedure Fail;
         function OK return Boolean;
      private
         Passed : Boolean := True;
      end Outcome;
      protected body Outcome is
         procedure Fail is
         begin
            Passed := False;
         end Fail;
         function OK return Boolean is (Passed);
      end Outcome;
      task type Worker;
      task body Worker is
      begin
         for I in 1 .. 100 loop
            declare
               Copy : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.With_Field
                 (Shared, "copy", Stabbypossum_JSON.Field (Shared, "payload"));
            begin
               pragma Assert (Encoded (Shared) = "{""payload"":[1,2,3],""original"":true}");
               pragma Assert (Encoded (Stabbypossum_JSON.Field (Copy, "copy")) = "[1,2,3]");
            end;
         end loop;
      exception
         when others => Outcome.Fail;
      end Worker;
   begin
      declare
         Workers : array (1 .. 8) of Worker;
         pragma Unreferenced (Workers);
      begin
         null;
      end;
      pragma Assert (Outcome.OK);
   end;
   pragma Assert (Stabbypossum_JSON.Is_Valid_JSON ("null"));
   pragma Assert (Stabbypossum_JSON.Is_Valid_JSON ("42"));
   pragma Assert (not Stabbypossum_JSON.Is_Valid_JSON (""));
   pragma Assert (not Stabbypossum_JSON.Is_Valid_JSON ("{} trailing"));
   pragma Assert (not Stabbypossum_JSON.Is_Valid_JSON ("{""a"":1,""a"":2}"));
   pragma Assert (not Stabbypossum_JSON.Is_Valid_JSON ([1 .. 65 => '[']));
   pragma Assert (not Stabbypossum_JSON.Is_Valid_JSON ([1 .. 1_048_577 => ' ']));
   for Byte in 0 .. 255 loop
      declare
         Input : constant String := "{" & Character'Val (Byte);
      begin
         pragma Assert (Stabbypossum_JSON.Is_Valid_JSON (Input) = (Byte = Character'Pos ('}')));
      end;
   end loop;
   declare
      Child : Stabbypossum_JSON.Value;
   begin
      declare
         Parent : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Read
           ("{""text"":""survives"",""n"":12,""flag"":true,""empty"":null}");
      begin
         Child := Stabbypossum_JSON.Field (Parent, "text");
         pragma Assert (Stabbypossum_JSON.Integer_Field (Parent, "n") = 12);
         pragma Assert (Stabbypossum_JSON.Boolean_Field (Parent, "flag"));
         pragma Assert (Stabbypossum_JSON.Has_Field (Parent, "empty"));
         pragma Assert (not Stabbypossum_JSON.Has_Field (Parent, "missing"));
         pragma Assert (Stabbypossum_JSON.String_Field (Parent, "n", "fallback") = "fallback");
      end;
      pragma Assert (Stabbypossum_JSON.As_String (Child) = "survives");
      for I in 1 .. 100 loop
         declare
            Copy : constant Stabbypossum_JSON.Value := Child;
         begin
            pragma Assert (Stabbypossum_JSON.As_String (Copy) = "survives");
         end;
      end loop;
      Child := Stabbypossum_JSON.Element (Stabbypossum_JSON.Read ("[""array child""]"), 1);
      pragma Assert (Stabbypossum_JSON.As_String (Child) = "array child");
   end;
   Check := Roundtrip_Payload (" { ""a"" : 1 } ", "fixture", Value);
   pragma Assert (Check.Status = JSON_OK and To_String (Value) = "{""a"":1}");
   Check := Roundtrip_Payload ("[]", "fixture", Value);
   pragma Assert (Check.Status = JSON_Not_Object and Length (Value) = 0);
   Check := Roundtrip_Container_Payload ("[1,null,true]", "fixture", Value);
   pragma Assert (Check.Status = JSON_OK and To_String (Value) = "[1,null,true]");
   Check := Roundtrip_Payload ("{""a"":1,""a"":2}", "fixture", Value);
   pragma Assert (Check.Status = JSON_Parse_Failed and Length (Value) = 0);
   Check := Roundtrip_Payload ("{} trailing", "fixture", Value);
   pragma Assert (Check.Status = JSON_Parse_Failed and Length (Value) = 0);
   Check := Roundtrip_Payload ("null", "fixture", Value);
   pragma Assert (Check.Status = JSON_Not_Object and Length (Value) = 0);
   Ada.Text_IO.Put_Line ("application JSON boundary PASS without GNATCOLL or AWS");
end Boundary_Selftest;
