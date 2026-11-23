with Ada.Text_IO;
with Stabbypossum_HTTP_Response; use Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Fields;
procedure HTTP_Response_Selftest is
   Item : Data := Build ("application/octet-stream", "A" & ASCII.NUL & "B");
   Copy : Data;
   Rejected : Boolean := False;
begin
   pragma Assert (Content_Length (Item) = 3);
   pragma Assert (Message_Body (Item) = "A" & ASCII.NUL & "B");
   pragma Assert (Content_Type (Item) = "application/octet-stream");
   pragma Assert (Status_Code (Item) = 200 and then Mode (Item) = Message);
   Add_Header (Item, "Set-Cookie", "a=1");
   Add_Header (Item, "Set-Cookie", "b=2");
   Copy := Item;
   Update_Header (Item, "Set-Cookie", "c=3", N => 2);
   pragma Assert (Header (Item, "Set-Cookie") = "a=1, c=3");
   pragma Assert (Header (Copy, "Set-Cookie") = "a=1, b=2");
   pragma Assert (Stabbypossum_HTTP_Fields.Occurrences (Header (Item), "set-cookie") = 2);
   Set_Content_Length (Item);
   pragma Assert (Header (Item, "Content-Length") = "3");
   Set_Status_Code (Item, 303);
   Set_Location (Item, "/home");
   pragma Assert (Status_Code (Item) = 303 and then Header (Item, "Location") = "/home");
   begin
      Update_Header (Item, "Location", "/" & ASCII.CR & ASCII.LF & "x: y");
   exception
      when Constraint_Error => Rejected := True;
   end;
   pragma Assert (Rejected and then Header (Item, "Location") = "/home");
   Item := Acknowledge (404);
   pragma Assert (Status_Code (Item) = 404 and then Mode (Item) = Header_Only);
   pragma Assert (Content_Length (Item) = 0);
   Item := Build_File ("video/mp4", "/srv/s/post-a.mp4", 4_194_304);
   pragma Assert (Mode (Item) = File_Body and then Status_Code (Item) = 200);
   pragma Assert (File_Path (Item) = "/srv/s/post-a.mp4");
   pragma Assert (Content_Length (Item) = 4_194_304 and then Message_Body (Item) = "");
   pragma Assert (Content_Type (Item) = "video/mp4");
   Item := Continue;
   pragma Assert (Status_Code (Item) = 100 and then Mode (Item) = No_Data);
   Ada.Text_IO.Put_Line ("HTTP response binary body, ownership, cookies and redirects PASS");
end HTTP_Response_Selftest;
