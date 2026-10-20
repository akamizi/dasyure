with Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_JSON_Lexical_Boundary;
with Stabbypossum_Sanitization_Helpers;

procedure Stabbypossum_Spool_V2_Phase_Three_Selftest is
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON_Lexical_Boundary;

   function Status_Of
     (Value   : String;
      Profile : Scan_Profile := Spool_Control) return Scan_Status
   is
   begin
      return Scan_Object (Value, Profile).Status;
   end Status_Of;

   function Repeated (Value : String; Count : Natural) return String is
      Result : Unbounded_String;
   begin
      for Index in 1 .. Count loop
         Append (Result, Value);
      end loop;
      return To_String (Result);
   end Repeated;

   function Nested_Array (Levels : Natural) return String is
     (Repeated ("[", Levels) & "0" & Repeated ("]", Levels));

   function Object_With_Members (Count : Natural) return String is
      Result : Unbounded_String := To_Unbounded_String ("{");
   begin
      for Index in 1 .. Count loop
         if Index > 1 then
            Append (Result, ",");
         end if;
         Append (Result, '"' & Natural'Image (Index) & """:0");
      end loop;
      Append (Result, "}");
      return To_String (Result);
   end Object_With_Members;

   function Array_With_Elements (Count : Natural) return String is
      Result : Unbounded_String := To_Unbounded_String ("[");
   begin
      for Index in 1 .. Count loop
         if Index > 1 then
            Append (Result, ",");
         end if;
         Append (Result, "0");
      end loop;
      Append (Result, "]");
      return To_String (Result);
   end Array_With_Elements;

   function Timeline_Sized_Object return String is
      Result : Unbounded_String := To_Unbounded_String ("{");
   begin
      for Index in 1 .. 9 loop
         if Index > 1 then
            Append (Result, ",");
         end if;
         Append
           (Result,
            '"' & Natural'Image (Index) & """:"""
            & Repeated ("a", 65_536) & '"');
      end loop;
      Append (Result, "}");
      return To_String (Result);
   end Timeline_Sized_Object;

   function Object_At_Node_Limit (Exceeded : Boolean) return String is
      Result : Unbounded_String := To_Unbounded_String ("{");
      --  Root plus 4,096 array nodes containing seven scalar nodes each is
      --  exactly 32,769 nodes.  The non-exceeded fixture removes one scalar.
   begin
      for Index in 1 .. 4_096 loop
         if Index > 1 then
            Append (Result, ",");
         end if;
         Append (Result, '"' & Natural'Image (Index) & """:");
         Append
           (Result,
            Array_With_Elements
              (if not Exceeded and then Index = 4_096 then 6 else 7));
      end loop;
      Append (Result, "}");
      return To_String (Result);
   end Object_At_Node_Limit;

   Overlong_UTF8 : constant String :=
     "{""x"":""" & Character'Val (16#C0#) & Character'Val (16#AF#)
     & """}";
   BOM : constant String :=
     Character'Val (16#EF#) & Character'Val (16#BB#)
     & Character'Val (16#BF#) & "{}";
   Truncated_UTF8 : constant String :=
     "{""x"":""" & Character'Val (16#E2#) & Character'Val (16#82#)
     & """}";
   Too_High_UTF8 : constant String :=
     "{""x"":""" & Character'Val (16#F4#) & Character'Val (16#90#)
     & Character'Val (16#80#) & Character'Val (16#80#) & """}";
begin
   pragma Assert (Status_Of ("{}") = Scan_OK);
   pragma Assert (Status_Of ("{""a"":1,""b"":[true,false,null]}") = Scan_OK);
   pragma Assert
     (Status_Of (" { ""a"" : 1 } " & ASCII.LF, ActivityPub_Document)
      = Scan_OK);
   pragma Assert
     (Status_Of (" {""a"":1}", Spool_Control) = Invalid_Root);
   pragma Assert (Status_Of ("{}" & ASCII.LF) = Scan_OK);
   pragma Assert (Status_Of ("{}" & ASCII.LF & ASCII.LF) = Invalid_JSON);
   pragma Assert (Status_Of ("[]") = Invalid_Root);
   pragma Assert (Status_Of ("{""a"":1,""a"":2}") = Duplicate_Key);
   pragma Assert
     (Status_Of ("{""a"":1,""\u0061"":2}") = Duplicate_Key);
   pragma Assert
     (Status_Of ("{""x"":""\uD83D\uDE00""}") = Scan_OK);
   pragma Assert
     (Status_Of ("{""x"":""\uD83D""}") = Invalid_UTF8);
   pragma Assert
     (Status_Of ("{""x"":""\uDE00""}") = Invalid_UTF8);
   pragma Assert (Status_Of (Overlong_UTF8) = Invalid_UTF8);
   pragma Assert (Status_Of (Truncated_UTF8) = Invalid_UTF8);
   pragma Assert (Status_Of (Too_High_UTF8) = Invalid_UTF8);
   pragma Assert (Status_Of (BOM) = Invalid_UTF8);
   pragma Assert
     (Status_Of
        ("{""x"":""" & Repeated ("a", 65_536) & """}")
      = Scan_OK);
   pragma Assert
     (Status_Of
        ("{""" & Repeated ("a", 257) & """:0}")
      = Member_Name_Limit_Exceeded);
   pragma Assert
     (Status_Of
        ("{""x"":""" & Repeated ("a", 65_537) & """}")
      = String_Limit_Exceeded);
   pragma Assert
     (Status_Of
        ("{""raw"":{""body_base64"":"""
         & Repeated ("a", 65_537) & """}}")
      = Scan_OK);
   pragma Assert
     (Status_Of
        ("{""raw"":{""body_base64"":{""body_base64"":"""
         & Repeated ("a", 65_537) & """}}}")
      = String_Limit_Exceeded);
   pragma Assert
     (Status_Of ("{""x"":""\u0000""}") = Scan_OK);
   pragma Assert
     (Status_Of ("{""a"":1,""\u0061"":2}") = Duplicate_Key);
   pragma Assert
     (Status_Of ("{""outer"":{""a"":1,""\u0061"":2}}")
      = Duplicate_Key);
   pragma Assert
     (Status_Of ("{""x"":""\uD83D\u0041""}") = Invalid_UTF8);
   pragma Assert
     (Status_Of ("{""x"":""\u12G4""}") = Invalid_JSON);
   pragma Assert
     (Status_Of ("{""x"":""\q""}") = Invalid_JSON);
   pragma Assert
     (Status_Of ("{""x"":""" & ASCII.LF & """}") = Invalid_JSON);
   pragma Assert
     (Status_Of ("{""x"":""é""}") = Scan_OK);

   pragma Assert
     (Status_Of ("{""x"":""" & Repeated ("a", 349_529) & """}")
      = String_Limit_Exceeded);
   pragma Assert
     (Status_Of
        ("{""raw"":{""body_base64"":"""
         & Repeated
             ("a", Stabbypossum_Sanitization_Helpers.Max_Acquired_Base64_Bytes)
         & """}}")
      = Scan_OK);
   pragma Assert
     (Status_Of
        ("{""raw"":{""body_base64"":"""
         & Repeated
             ("a",
              Stabbypossum_Sanitization_Helpers.Max_Acquired_Base64_Bytes + 1)
         & """}}")
      = String_Limit_Exceeded);

   pragma Assert
     (Status_Of ("{""x"":" & Nested_Array (63) & "}") = Scan_OK);
   pragma Assert
     (Status_Of ("{""x"":" & Nested_Array (64) & "}")
      = Depth_Limit_Exceeded);
   pragma Assert (Status_Of (Object_With_Members (4_096)) = Scan_OK);
   pragma Assert
     (Status_Of (Object_With_Members (4_097)) = Member_Limit_Exceeded);
   pragma Assert
     (Status_Of ("{""x"":" & Array_With_Elements (4_096) & "}")
      = Scan_OK);
   pragma Assert
     (Status_Of ("{""x"":" & Array_With_Elements (4_097) & "}")
      = Array_Limit_Exceeded);
   pragma Assert (Status_Of (Object_At_Node_Limit (False)) = Scan_OK);
   pragma Assert
     (Status_Of (Object_At_Node_Limit (True)) = Node_Limit_Exceeded);

   pragma Assert
     (Status_Of
        (Repeated
           ("x", Stabbypossum_Sanitization_Helpers.Max_Durable_Control_Bytes + 1))
      = Input_Too_Large);
   pragma Assert
     (Status_Of (Timeline_Sized_Object, Spool_Control) = Input_Too_Large);
   pragma Assert
     (Status_Of (Timeline_Sized_Object, Timeline_Page) = Scan_OK);
   pragma Assert
     (Status_Of
        (Repeated
           ("x",
            Stabbypossum_Sanitization_Helpers.Max_ActivityPub_Raw_Body_Bytes + 1),
         ActivityPub_Document)
      = Input_Too_Large);
   pragma Assert (Status_Of ("{""a"":01}") = Invalid_JSON);
   pragma Assert (Status_Of ("{""a"":1.}") = Invalid_JSON);
   pragma Assert (Status_Of ("{""a"":1e}") = Invalid_JSON);
   pragma Assert (Status_Of ("{""a"":true}garbage") = Invalid_JSON);

   Ada.Text_IO.Put_Line ("spool v2 phase-three lexical self-test ok");
end Stabbypossum_Spool_V2_Phase_Three_Selftest;
