with Ada.Strings.Unbounded;
with Ada.Streams;
with Stabbypossum_HTTP_Fields;
package Stabbypossum_HTTP_Response is
   subtype Status_Number is Positive range 100 .. 599;
   --  File_Body: the body is a file the server sends from disk, never
   --  read into memory (a user's media can be megabytes, and every copy
   --  of a body a handler task makes stays with that task).
   type Data_Mode is (Header_Only, Message, No_Data, File_Body);
   type Data is private;
   function Build
     (Content_Type, Message_Body : String; Status_Code : Status_Number := 200) return Data;
   function Build
     (Content_Type : String; UString_Message : Ada.Strings.Unbounded.Unbounded_String;
      Status_Code : Status_Number := 200) return Data;
   function Build
     (Content_Type : String; Message_Body : Ada.Streams.Stream_Element_Array;
      Status_Code : Status_Number := 200) return Data;
   function Build_File
     (Content_Type, Path : String; Size : Natural;
      Status_Code : Status_Number := 200) return Data;
   function File_Path (Item : Data) return String;
   function Acknowledge
     (Status_Code : Status_Number; Message_Body : String := "";
      Content_Type : String := "text/html") return Data;
   function Continue return Data;
   function Mode (Item : Data) return Data_Mode;
   function Status_Code (Item : Data) return Status_Number;
   function Content_Length (Item : Data) return Natural;
   function Content_Type (Item : Data) return String;
   function Message_Body (Item : Data) return String;
   --  The body itself, shared, not copied: read it in slices (see
   --  Native_Unbounded_Copy), never whole onto the secondary stack.
   function Body_Text (Item : Data) return Ada.Strings.Unbounded.Unbounded_String;
   function Message_Body (Item : Data) return Ada.Streams.Stream_Element_Array;
   type Authentication_Mode is (Basic);
   procedure Set_Authentication (Item : in out Data; Realm : String; Mode : Authentication_Mode);
   function Header (Item : Data) return Stabbypossum_HTTP_Fields.List;
   function Header (Item : Data; Name : String) return String;
   procedure Add_Header (Item : in out Data; Name, Value : String);
   procedure Update_Header (Item : in out Data; Name, Value : String; N : Positive := 1);
   procedure Set_Headers (Item : in out Data; Headers : Stabbypossum_HTTP_Fields.List);
   procedure Set_Content_Length (Item : in out Data);
   procedure Set_Location (Item : in out Data; Location : String);
   procedure Set_Status_Code (Item : in out Data; Status : Status_Number);
private
   type Data is record
      Code : Status_Number := 500;
      Kind : Data_Mode := No_Data;
      Fields : Stabbypossum_HTTP_Fields.List;
      Bytes : Ada.Strings.Unbounded.Unbounded_String;
      File : Ada.Strings.Unbounded.Unbounded_String;
      File_Bytes : Natural := 0;
   end record;
end Stabbypossum_HTTP_Response;
