with Ada.Text_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Dasyure_JSON_Boundary; use Dasyure_JSON_Boundary;
with Dasyure_JSON_Helpers; use Dasyure_JSON_Helpers;
with Dasyure_JSON;
with Interfaces;
with Dasyure_ActivityPub_Boundary;
with Dasyure_ActivityPub_Helpers;
procedure Boundary_Selftest is
   use type Dasyure_JSON.Parse_Result;
   Value : Unbounded_String := To_Unbounded_String ("old data");
   Check : JSON_Check_Result;
   function Encoded (Item : Dasyure_JSON.Value) return String is
      Buffer : String (11 .. 2_058);
      Count : Natural;
      Status : Dasyure_JSON.Parse_Result;
   begin
      Dasyure_JSON.Serialize (Item, Buffer, Count, Status);
      pragma Assert (Status = Dasyure_JSON.Parse_OK);
      return Buffer (Buffer'First .. Buffer'First + Count - 1);
   end Encoded;
begin
   declare
      Result : Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Result;
      Object : constant Dasyure_JSON.Value := Dasyure_JSON.With_Field
        (Dasyure_JSON.Create_Object, "type", Dasyure_JSON.Create ("Note"));
   begin
      Result := Dasyure_ActivityPub_Boundary.Marshal_Object (Object, "fixture", Value);
      pragma Assert (Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Accepted (Result));
      pragma Assert (To_String (Value) = "{""type"":""Note""}");
      Result := Dasyure_ActivityPub_Boundary.Marshal_Object
        (Dasyure_JSON.Create_Array, "fixture", Value);
      pragma Assert (not Dasyure_ActivityPub_Helpers.ActivityPub_Marshal_Accepted (Result));
      pragma Assert (Length (Value) = 0);
   end;
   declare
      Original : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
      Kept : Dasyure_JSON.Value;
      Count : Natural := 0;
      procedure Visit (Name : String; Data : Dasyure_JSON.Value) is
      begin
         Count := Count + 1;
         pragma Assert (Name = (if Count = 1 then "first" else "second"));
         pragma Assert (Dasyure_JSON.As_String (Data) = Name);
         -- Replace the caller's handle during traversal; the iterator must
         -- keep the original document and the retained child alive.
         Original := Dasyure_JSON.Create_Null;
         Kept := Data;
      end Visit;
      Callback_Error : exception;
      procedure Stop (Name : String; Data : Dasyure_JSON.Value) is
         pragma Unreferenced (Name, Data);
      begin
         raise Callback_Error;
      end Stop;
   begin
      pragma Assert (Encoded (Original) = "{}");
      pragma Assert (Encoded (Dasyure_JSON.Create_Array) = "[]");
      pragma Assert (Encoded (Dasyure_JSON.Create_Null) = "null");
      pragma Assert (Encoded (Dasyure_JSON.Create (True)) = "true");
      pragma Assert (Encoded (Dasyure_JSON.Create (False)) = "false");
      pragma Assert (Encoded (Dasyure_JSON.Create (Long_Float'(1.5))) = "1.5");
      pragma Assert (Encoded (Dasyure_JSON.Create (Interfaces.Integer_64'First))
                     = "-9223372036854775808");
      pragma Assert (Encoded (Dasyure_JSON.Create (Interfaces.Integer_64'Last))
                     = "9223372036854775807");
      pragma Assert (Encoded (Dasyure_JSON.Create ("a" & ASCII.NUL & "b"))
                     = """a\u0000b""");
      pragma Assert (Encoded (Dasyure_JSON.Create ("")) = """""");
      Dasyure_JSON.Iterate (Original, Visit'Access);
      pragma Assert (Count = 0);
      Original := Dasyure_JSON.With_Field
        (Original, "first", Dasyure_JSON.Create ("first"));
      Original := Dasyure_JSON.With_Field
        (Original, "second", Dasyure_JSON.Create ("second"));
      begin
         Dasyure_JSON.Iterate (Original, Stop'Access);
         raise Program_Error with "callback exception swallowed";
      exception
         when Callback_Error => null;
      end;
      Dasyure_JSON.Iterate (Original, Visit'Access);
      pragma Assert (Count = 2 and Encoded (Original) = "null");
      pragma Assert (Dasyure_JSON.As_String (Kept) = "second");
      begin
         Original := Dasyure_JSON.Create ([1 => Character'Val (255)]);
         raise Program_Error with "invalid UTF-8 constructor accepted";
      exception
         when Dasyure_JSON.Invalid_JSON => null;
      end;
      begin
         Original := Dasyure_JSON.Create ("hello", Budget => 1);
         raise Program_Error with "constructor budget not enforced";
      exception
         when Dasyure_JSON.Resource_Limit => null;
      end;
      pragma Assert (Encoded (Original) = "null");
   end;
   declare
      Original : constant Dasyure_JSON.Value := Dasyure_JSON.Read ("{""a"":1}");
      Changed : Dasyure_JSON.Value := Dasyure_JSON.With_Field
        (Original, "b", Dasyure_JSON.Read ("[true,null]"));
      Child : Dasyure_JSON.Value := Dasyure_JSON.Field (Changed, "b");
      Tiny : String (7 .. 8);
      Empty : String (1 .. 0);
      Count : Natural;
      Status : Dasyure_JSON.Parse_Result;
   begin
      pragma Assert (Encoded (Original) = "{""a"":1}");
      pragma Assert (Encoded (Changed) = "{""a"":1,""b"":[true,null]}");
      Changed := Dasyure_JSON.Without_Field (Changed, "a");
      Changed := Dasyure_JSON.Without_Field (Changed, "absent");
      pragma Assert (Encoded (Changed) = "{""b"":[true,null]}");
      Changed := Dasyure_JSON.Read ("null");
      pragma Assert (Encoded (Changed) = "null");
      pragma Assert (Encoded (Child) = "[true,null]");
      Child := Dasyure_JSON.With_Element (Child, Original);
      pragma Assert (Encoded (Child) = "[true,null,{""a"":1}]");
      Dasyure_JSON.Serialize (Child, Tiny, Count, Status);
      pragma Assert (Status /= Dasyure_JSON.Parse_OK and Count = 0);
      pragma Assert (Tiny = [Tiny'Range => Character'Val (0)]);
      Dasyure_JSON.Serialize (Child, Empty, Count, Status);
      pragma Assert (Status /= Dasyure_JSON.Parse_OK and Count = 0);
      begin
         Changed := Dasyure_JSON.With_Field (Original, "z", Child, Budget => 1);
         raise Program_Error with "allocation limit not enforced";
      exception
         when Dasyure_JSON.Resource_Limit => null;
      end;
      pragma Assert (Encoded (Original) = "{""a"":1}");
      pragma Assert (Encoded (Changed) = "null");
      begin
         Changed := Dasyure_JSON.With_Field
           (Original, [1 => Character'Val (255)], Child);
         raise Program_Error with "invalid UTF-8 field accepted";
      exception
         when Dasyure_JSON.Invalid_JSON => null;
      end;
      begin
         Changed := Dasyure_JSON.With_Element (Original, Child);
         raise Program_Error with "append to object accepted";
      exception
         when Dasyure_JSON.Wrong_Type => null;
      end;
      for I in 1 .. 300 loop
         pragma Assert (Encoded (Child) = "[true,null,{""a"":1}]");
      end loop;
      declare
         Deep : constant Dasyure_JSON.Value := Dasyure_JSON.Read
           ([1 .. 64 => '['] & "0" & [1 .. 64 => ']']);
      begin
         Changed := Dasyure_JSON.With_Field (Original, "deep", Deep);
         raise Program_Error with "combined nesting limit not enforced";
      exception
         when Dasyure_JSON.Resource_Limit => null;
      end;
      pragma Assert (Encoded (Dasyure_JSON.Read ("9223372036854775807"))
        = "9223372036854775807");
      pragma Assert (Encoded (Dasyure_JSON.Read ("""a\u0000b""")) = """a\u0000b""");
   end;
   declare
      Shared : constant Dasyure_JSON.Value := Dasyure_JSON.Read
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
               Copy : constant Dasyure_JSON.Value := Dasyure_JSON.With_Field
                 (Shared, "copy", Dasyure_JSON.Field (Shared, "payload"));
            begin
               pragma Assert (Encoded (Shared) = "{""payload"":[1,2,3],""original"":true}");
               pragma Assert (Encoded (Dasyure_JSON.Field (Copy, "copy")) = "[1,2,3]");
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
   pragma Assert (Dasyure_JSON.Is_Valid_JSON ("null"));
   pragma Assert (Dasyure_JSON.Is_Valid_JSON ("42"));
   pragma Assert (not Dasyure_JSON.Is_Valid_JSON (""));
   pragma Assert (not Dasyure_JSON.Is_Valid_JSON ("{} trailing"));
   pragma Assert (not Dasyure_JSON.Is_Valid_JSON ("{""a"":1,""a"":2}"));
   pragma Assert (not Dasyure_JSON.Is_Valid_JSON ([1 .. 65 => '[']));
   pragma Assert (not Dasyure_JSON.Is_Valid_JSON ([1 .. 1_048_577 => ' ']));
   for Byte in 0 .. 255 loop
      declare
         Input : constant String := "{" & Character'Val (Byte);
      begin
         pragma Assert (Dasyure_JSON.Is_Valid_JSON (Input) = (Byte = Character'Pos ('}')));
      end;
   end loop;
   declare
      Child : Dasyure_JSON.Value;
   begin
      declare
         Parent : constant Dasyure_JSON.Value := Dasyure_JSON.Read
           ("{""text"":""survives"",""n"":12,""flag"":true,""empty"":null}");
      begin
         Child := Dasyure_JSON.Field (Parent, "text");
         pragma Assert (Dasyure_JSON.Integer_Field (Parent, "n") = 12);
         pragma Assert (Dasyure_JSON.Boolean_Field (Parent, "flag"));
         pragma Assert (Dasyure_JSON.Has_Field (Parent, "empty"));
         pragma Assert (not Dasyure_JSON.Has_Field (Parent, "missing"));
         pragma Assert (Dasyure_JSON.String_Field (Parent, "n", "fallback") = "fallback");
      end;
      pragma Assert (Dasyure_JSON.As_String (Child) = "survives");
      for I in 1 .. 100 loop
         declare
            Copy : constant Dasyure_JSON.Value := Child;
         begin
            pragma Assert (Dasyure_JSON.As_String (Copy) = "survives");
         end;
      end loop;
      Child := Dasyure_JSON.Element (Dasyure_JSON.Read ("[""array child""]"), 1);
      pragma Assert (Dasyure_JSON.As_String (Child) = "array child");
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
