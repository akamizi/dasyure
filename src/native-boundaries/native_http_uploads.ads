with Ada.Finalization;
with Ada.Strings.Unbounded;
with Interfaces.C;
with Interfaces.C.Strings;
with System;
with Stabbypossum_HTTP_Request;
with Stabbypossum_HTTP_Attachments;
with Stabbypossum_HTTP_Parameters;
package Native_HTTP_Uploads is
   type Session is new Ada.Finalization.Limited_Controlled with private;
   procedure Parse
     (Owner : in out Session; Request : in out Stabbypossum_HTTP_Request.Data;
      Connection : System.Address; Body_Address : Interfaces.C.Strings.chars_ptr; Size : Interfaces.C.size_t;
      Root : String; Success : out Boolean);
private
   type Session is new Ada.Finalization.Limited_Controlled with record
      Root, Name, Filename, Media_Type, Bytes : Ada.Strings.Unbounded.Unbounded_String;
      Files : Stabbypossum_HTTP_Attachments.List;
      Form : Stabbypossum_HTTP_Parameters.List;
      Have_Part : Boolean := False;
      Failed : Boolean := False;
      Parts : Natural := 0;
   end record;
   overriding procedure Finalize (Owner : in out Session);
end Native_HTTP_Uploads;
