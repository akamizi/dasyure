with Ada.Strings.Fixed;
with Stabbypossum_Byte_Strings;
package body Stabbypossum_HTTP_Response is
   use Ada.Strings.Unbounded;
   function Message_Body (Item : Data) return Ada.Streams.Stream_Element_Array is
     (Stabbypossum_Byte_Strings.To_Bytes (To_String (Item.Bytes)));
   procedure Set_Authentication (Item : in out Data; Realm : String; Mode : Authentication_Mode) is
      pragma Unreferenced (Mode);
      Escaped : Unbounded_String;
   begin
      for Ch of Realm loop
         if Ch = '"' or else Ch = '\' then
            Append (Escaped, '\');
         end if;
         Append (Escaped, Ch);
      end loop;
      Update_Header (Item, "WWW-Authenticate", "Basic realm=""" & To_String (Escaped) & """");
   end Set_Authentication;
   use type Stabbypossum_HTTP_Fields.Add_Result;
   procedure Add_Header (Item : in out Data; Name, Value : String) is
      Result : Stabbypossum_HTTP_Fields.Add_Result;
   begin
      Stabbypossum_HTTP_Fields.Try_Add (Item.Fields, Name, Value, Result);
      if Result /= Stabbypossum_HTTP_Fields.Added then
         raise Constraint_Error with "invalid or excessive response headers";
      end if;
   end Add_Header;
   procedure Update_Header (Item : in out Data; Name, Value : String; N : Positive := 1) is
      Result : Stabbypossum_HTTP_Fields.Add_Result;
   begin
      Stabbypossum_HTTP_Fields.Try_Update (Item.Fields, Name, Value, Result, N);
      if Result /= Stabbypossum_HTTP_Fields.Added then
         raise Constraint_Error with "invalid or excessive response headers";
      end if;
   end Update_Header;
   function Build
     (Content_Type, Message_Body : String; Status_Code : Status_Number := 200) return Data
   is
   begin
      return Build (Content_Type, To_Unbounded_String (Message_Body), Status_Code);
   end Build;
   function Build
     (Content_Type : String; UString_Message : Unbounded_String;
      Status_Code : Status_Number := 200) return Data
   is
      Result : Data;
   begin
      Result.Code := Status_Code;
      Result.Kind := Message;
      Result.Bytes := UString_Message;
      Add_Header (Result, "Content-Type", Content_Type);
      return Result;
   end Build;
   function Build
     (Content_Type : String; Message_Body : Ada.Streams.Stream_Element_Array;
      Status_Code : Status_Number := 200) return Data
   is
   begin
      return Build (Content_Type, Stabbypossum_Byte_Strings.To_String (Message_Body), Status_Code);
   end Build;
   function Build_File
     (Content_Type, Path : String; Size : Natural;
      Status_Code : Status_Number := 200) return Data
   is
      Result : Data;
   begin
      Result.Code := Status_Code;
      Result.Kind := File_Body;
      Result.File := To_Unbounded_String (Path);
      Result.File_Bytes := Size;
      Add_Header (Result, "Content-Type", Content_Type);
      return Result;
   end Build_File;
   function File_Path (Item : Data) return String is (To_String (Item.File));
   function Acknowledge
     (Status_Code : Status_Number; Message_Body : String := "";
      Content_Type : String := "text/html") return Data
   is
      Result : Data := Build (Content_Type, Message_Body, Status_Code);
   begin
      if Message_Body = "" then
         Result.Kind := Header_Only;
      end if;
      return Result;
   end Acknowledge;
   function Continue return Data is
      Result : Data;
   begin
      Result.Code := 100;
      return Result;
   end Continue;
   function Mode (Item : Data) return Data_Mode is (Item.Kind);
   function Status_Code (Item : Data) return Status_Number is (Item.Code);
   function Content_Length (Item : Data) return Natural is
     (if Item.Kind = File_Body then Item.File_Bytes else Length (Item.Bytes));
   function Content_Type (Item : Data) return String is (Header (Item, "content-type"));
   function Message_Body (Item : Data) return String is (To_String (Item.Bytes));
   function Body_Text (Item : Data) return Unbounded_String is (Item.Bytes);
   function Header (Item : Data) return Stabbypossum_HTTP_Fields.List is (Item.Fields);
   function Header (Item : Data; Name : String) return String is
     (Stabbypossum_HTTP_Fields.Get_Values (Item.Fields, Name));
   procedure Set_Headers (Item : in out Data; Headers : Stabbypossum_HTTP_Fields.List) is
   begin
      Item.Fields := Headers;
   end Set_Headers;
   procedure Set_Content_Length (Item : in out Data) is
   begin
      Update_Header
        (Item, "Content-Length",
         Ada.Strings.Fixed.Trim (Natural'Image (Content_Length (Item)), Ada.Strings.Both));
   end Set_Content_Length;
   procedure Set_Location (Item : in out Data; Location : String) is
   begin
      Update_Header (Item, "Location", Location);
   end Set_Location;
   procedure Set_Status_Code (Item : in out Data; Status : Status_Number) is
   begin
      Item.Code := Status;
   end Set_Status_Code;
end Stabbypossum_HTTP_Response;
