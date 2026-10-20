with Ada.Strings.Unbounded;
with Stabbypossum_HTTP_Fields;
with Stabbypossum_HTTP_Parameters;
with Ada.Streams;
with Stabbypossum_HTTP_Attachments;
package Stabbypossum_HTTP_Request is
   -- Owned transport-neutral input. Raw target/body are never decoded or
   -- reconstructed: HTTP signatures must see the bytes that arrived.
   type Data is private;
   function Build
     (Method, Raw_Target : String; Headers : Stabbypossum_HTTP_Fields.List;
      Body_Bytes : Ada.Strings.Unbounded.Unbounded_String;
      Body_Uploaded : Boolean := True; Version : String := "HTTP/1.1";
      Received_Bytes : Natural := 0) return Data;
   type Request_Method is (GET, HEAD, POST, PUT, DELETE, OPTIONS, EXTENSION_METHOD);
   type Authorization_Type is (No_Authorization, Basic, Other_Authorization);
   function Method (Item : Data) return Request_Method;
   function Method (Item : Data) return String;
   function URI (Item : Data) return String;
   function HTTP_Version (Item : Data) return String;
   function Is_Body_Uploaded (Item : Data) return Boolean;
   function Content_Length (Item : Data) return Ada.Streams.Stream_Element_Count;
   function Binary_Data (Item : Data) return Ada.Strings.Unbounded.Unbounded_String;
   function Parameters (Item : Data) return Stabbypossum_HTTP_Parameters.List;
   function Parameter (Item : Data; Name : String; N : Positive := 1) return String;
   function Authorization_Mode (Item : Data) return Authorization_Type;
   function Authorization_Name (Item : Data) return String;
   function Authorization_Password (Item : Data) return String;
   function Accept_Encoding (Item : Data) return String;
   function Attachments (Item : Data) return Stabbypossum_HTTP_Attachments.List;
   function Uploaded_Field_Name (Item : Data; Name : String) return String;
   function Uploaded_Field_Path (Item : Data; Name : String) return String;
   function Uploaded_Field_Content_Type (Item : Data; Name : String) return String;
   procedure Set_Uploads
     (Item : in out Data; Files : Stabbypossum_HTTP_Attachments.List;
      Form : Stabbypossum_HTTP_Parameters.List);
   function Request_Target (Item : Data) return String;
   function Raw_Path (Item : Data) return String;
   function Raw_Query (Item : Data) return String;
   function Header (Item : Data) return Stabbypossum_HTTP_Fields.List;
   function Header (Item : Data; Name : String) return String;
   function Content_Type (Item : Data) return String;
   function Binary_Size (Item : Data) return Ada.Streams.Stream_Element_Count;
   function Payload (Item : Data) return String;
private
   type Data is record
      Verb, Target, Bytes, Version : Ada.Strings.Unbounded.Unbounded_String;
      Fields : Stabbypossum_HTTP_Fields.List;
      Params : Stabbypossum_HTTP_Parameters.List;
      Files : Stabbypossum_HTTP_Attachments.List;
      Uploaded : Boolean := True;
      Received : Natural := 0;
      Query_Mark : Natural := 0;
   end record;
end Stabbypossum_HTTP_Request;
