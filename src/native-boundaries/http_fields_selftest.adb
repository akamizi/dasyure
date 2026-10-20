with Ada.Text_IO;
with Stabbypossum_HTTP_Fields; use Stabbypossum_HTTP_Fields;
with Stabbypossum_HTTP_Field_Helpers;
with Stabbypossum_HTTP_Request_Gate;
with Stabbypossum_HTTP_Strict_Helpers;
procedure HTTP_Fields_Selftest is
   use Stabbypossum_HTTP_Strict_Helpers;
   Headers : List;
   Result : Add_Result;
   procedure Add (Name, Value : String) is
   begin
      Try_Add (Headers, Name, Value, Result);
      pragma Assert (Result = Added);
   end Add;
begin
   Add ("X-TEST", "");
   Add ("x-test", "two");
   Add ("Set-Cookie", "a=1; HttpOnly");
   Add ("Set-Cookie", "b=2; Secure");
   pragma Assert (Get_Values (Headers, "X-Test") = ", two");
   pragma Assert (Occurrences (Headers, "set-cookie") = 2);
   pragma Assert (Get_Value (Headers, 3) = "a=1; HttpOnly");
   pragma Assert (Get_Value (Headers, 4) = "b=2; Secure");
   pragma Assert (Get_Name (Headers, 1) = "X-TEST");
   pragma Assert (Get_Name (Headers, 5) = "");
   declare
      Before : constant Natural := Byte_Count (Headers);
      Copy : List := Headers;
   begin
      Try_Add (Headers, "x", "ok" & ASCII.CR & ASCII.LF & "injected: yes", Result);
      pragma Assert (Result = Invalid_Header and then Byte_Count (Headers) = Before);
      Try_Add (Headers, "bad name", "ok", Result);
      pragma Assert (Result = Invalid_Header and then Count (Headers) = 4);
      Try_Add (Headers, "x", "ok", Result, Max_Bytes => Before + 2);
      pragma Assert (Result = Limit_Exceeded and then Byte_Count (Headers) = Before);
      Try_Add (Headers, "x", "ok", Result, Max_Fields => 4);
      pragma Assert (Result = Limit_Exceeded and then Count (Headers) = 4);
      Try_Add (Headers, "x", "ok", Result, Max_Bytes => Before + 3);
      pragma Assert (Result = Added and then Byte_Count (Headers) = Before + 3);
      Clear (Copy);
      pragma Assert (Count (Copy) = 0 and then Count (Headers) = 5);
   end;
   for Ch in Character loop
      declare
         Value : constant String := (1 => Ch);
         Expected : constant Boolean :=
           Ch = ASCII.HT or else Ch in ' ' .. '~' or else Character'Pos (Ch) >= 128;
      begin
         pragma Assert (Stabbypossum_HTTP_Field_Helpers.Value_Valid (Value) = Expected);
      end;
   end loop;
   pragma Assert (not Stabbypossum_HTTP_Field_Helpers.Name_Valid (""));
   pragma Assert (not Stabbypossum_HTTP_Field_Helpers.Name_Valid ("name:"));
   pragma Assert (Stabbypossum_HTTP_Field_Helpers.Fits (Natural'Last, 0, 0, Natural'Last));
   pragma Assert (not Stabbypossum_HTTP_Field_Helpers.Fits (Natural'Last, 1, 0, Natural'Last));
   Clear (Headers);
   pragma Assert (Count (Headers) = 0 and then Byte_Count (Headers) = 0);
   pragma Assert (Wire_Bytes (Headers) = 2);
   Add ("Host", "local.example");
   pragma Assert (Wire_Bytes (Headers) = 23);
   pragma Assert (Stabbypossum_HTTP_Request_Gate.Decide ("GET", "/", Headers) = Accept_Request);
   pragma Assert (Stabbypossum_HTTP_Request_Gate.Decide ("TRACE", "/", Headers) = Reject_Malformed);
   Add ("Content-Length", "0");
   pragma Assert (Stabbypossum_HTTP_Request_Gate.Decide ("POST", "/", Headers) = Accept_Request);
   Add ("content-length", "0");
   pragma Assert (Stabbypossum_HTTP_Request_Gate.Decide ("POST", "/", Headers) = Reject_Malformed);
   Clear (Headers);
   Add ("Host", "local.example");
   Add ("Upgrade", "WebSocket");
   pragma Assert (Stabbypossum_HTTP_Request_Gate.Decide ("GET", "/", Headers) = Reject_Websocket);
   Clear (Headers);
   Add ("Host", "local.example");
   Add ("X-Test", String'(1 .. Max_Header_Bytes => 'x'));
   pragma Assert (Stabbypossum_HTTP_Request_Gate.Decide ("GET", "/", Headers) = Reject_Malformed);
   Ada.Text_IO.Put_Line ("HTTP fields ownership, duplicates, injection and bounds PASS");
end HTTP_Fields_Selftest;
