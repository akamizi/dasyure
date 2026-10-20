with Ada.Characters.Handling;
with Ada.Strings.Fixed;
with Stabbypossum_Form_Boundary;
with Stabbypossum_HTTP_In_Helpers;
with Stabbypossum_Base64;
package body Stabbypossum_HTTP_Request is
   use Ada.Strings.Unbounded;
   function Build
     (Method, Raw_Target : String; Headers : Stabbypossum_HTTP_Fields.List;
      Body_Bytes : Unbounded_String;
      Body_Uploaded : Boolean := True; Version : String := "HTTP/1.1";
      Received_Bytes : Natural := 0) return Data
   is
      Target : constant Unbounded_String := To_Unbounded_String (Raw_Target);
   begin
      return Result : Data := (Verb => To_Unbounded_String (Method), Target => Target,
              Bytes => Body_Bytes, Fields => Headers,
              Version => To_Unbounded_String (Version), Uploaded => Body_Uploaded,
              Received => Natural'Max (Length (Body_Bytes), Received_Bytes),
              Params => <>, Files => <>, Query_Mark => Index (Target, "?")) do
         Stabbypossum_HTTP_Parameters.Parse (Result.Params, Raw_Query (Result));
         if Body_Uploaded
           and then Stabbypossum_HTTP_In_Helpers.Is_Form_Content_Type (Content_Type (Result))
         then
            Stabbypossum_HTTP_Parameters.Parse (Result.Params, To_String (Body_Bytes));
         end if;
      end return;
   end Build;
   function Method (Item : Data) return String is (To_String (Item.Verb));
   function Request_Target (Item : Data) return String is (To_String (Item.Target));
   function Raw_Path (Item : Data) return String is
     (if Item.Query_Mark = 0 then To_String (Item.Target)
      else Slice (Item.Target, 1, Item.Query_Mark - 1));
   function Raw_Query (Item : Data) return String is
     (if Item.Query_Mark = 0 or else Item.Query_Mark = Length (Item.Target) then ""
      else Slice (Item.Target, Item.Query_Mark + 1, Length (Item.Target)));
   function Header (Item : Data) return Stabbypossum_HTTP_Fields.List is (Item.Fields);
   function Header (Item : Data; Name : String) return String is
     (Stabbypossum_HTTP_Fields.Get_Values (Item.Fields, Name));
   function Content_Type (Item : Data) return String is (Header (Item, "Content-Type"));
   function Binary_Size (Item : Data) return Ada.Streams.Stream_Element_Count is
     (Ada.Streams.Stream_Element_Count (Item.Received));
   function Payload (Item : Data) return String is (To_String (Item.Bytes));
   function Binary_Data (Item : Data) return Unbounded_String is (Item.Bytes);
   function HTTP_Version (Item : Data) return String is (To_String (Item.Version));
   function Is_Body_Uploaded (Item : Data) return Boolean is (Item.Uploaded);
   function URI (Item : Data) return String is
     (Stabbypossum_Form_Boundary.URL_Decode (Raw_Path (Item), Plus_As_Space => False));
   function Parameters (Item : Data) return Stabbypossum_HTTP_Parameters.List is (Item.Params);
   function Parameter (Item : Data; Name : String; N : Positive := 1) return String is
     (Stabbypossum_HTTP_Parameters.Get (Item.Params, Name, N));
   function Method (Item : Data) return Request_Method is
      Verb : constant String := To_String (Item.Verb);
   begin
      if Verb = "GET" then return GET;
      elsif Verb = "HEAD" then return HEAD;
      elsif Verb = "POST" then return POST;
      elsif Verb = "PUT" then return PUT;
      elsif Verb = "DELETE" then return DELETE;
      elsif Verb = "OPTIONS" then return OPTIONS;
      else return EXTENSION_METHOD;
      end if;
   end Method;
   function Content_Length (Item : Data) return Ada.Streams.Stream_Element_Count is
      Raw : constant String := Ada.Strings.Fixed.Trim (Header (Item, "Content-Length"), Ada.Strings.Both);
      Value : Ada.Streams.Stream_Element_Count := 0;
      use type Ada.Streams.Stream_Element_Count;
   begin
      if Raw = "" then return Binary_Size (Item); end if;
      for Ch of Raw loop
         if Ch not in '0' .. '9' then raise Constraint_Error with "invalid content length"; end if;
         Value := Value * 10 + Character'Pos (Ch) - Character'Pos ('0');
      end loop;
      return Value;
   end Content_Length;
   function Basic_Credentials (Item : Data) return String is
      Raw : constant String := Header (Item, "Authorization");
   begin
      if Raw'Length < 6 or else Ada.Characters.Handling.To_Lower (Raw (1 .. 6)) /= "basic " then return "";
        end if;
      return Stabbypossum_Base64.Decode_Compatible (Raw (7 .. Raw'Last));
   exception
      when others => return "";
   end Basic_Credentials;
   function Authorization_Mode (Item : Data) return Authorization_Type is
   begin
      if Header (Item, "Authorization") = "" then return No_Authorization;
      elsif Ada.Strings.Fixed.Index (Basic_Credentials (Item), ":") /= 0 then return Basic;
      else return Other_Authorization;
      end if;
   end Authorization_Mode;
   function Authorization_Name (Item : Data) return String is
      Credentials : constant String := Basic_Credentials (Item);
      Colon : constant Natural := Ada.Strings.Fixed.Index (Credentials, ":");
   begin
      return (if Colon = 0 then "" else Credentials (Credentials'First .. Colon - 1));
   end Authorization_Name;
   function Authorization_Password (Item : Data) return String is
      Credentials : constant String := Basic_Credentials (Item);
      Colon : constant Natural := Ada.Strings.Fixed.Index (Credentials, ":");
   begin
      return (if Colon = 0 then "" else Credentials (Colon + 1 .. Credentials'Last));
   end Authorization_Password;
   function Accept_Encoding (Item : Data) return String is (Header (Item, "Accept-Encoding"));
   function Attachments (Item : Data) return Stabbypossum_HTTP_Attachments.List is (Item.Files);
   function Uploaded_Field_Name (Item : Data; Name : String) return String is
     (Stabbypossum_HTTP_Attachments.Filename
        (Stabbypossum_HTTP_Attachments.Find (Item.Files, Name)));
   function Uploaded_Field_Path (Item : Data; Name : String) return String is
     (Stabbypossum_HTTP_Attachments.Local_Filename
        (Stabbypossum_HTTP_Attachments.Find (Item.Files, Name)));
   function Uploaded_Field_Content_Type (Item : Data; Name : String) return String is
     (Stabbypossum_HTTP_Attachments.Content_Type
        (Stabbypossum_HTTP_Attachments.Find (Item.Files, Name)));
   procedure Set_Uploads
     (Item : in out Data; Files : Stabbypossum_HTTP_Attachments.List;
      Form : Stabbypossum_HTTP_Parameters.List) is
   begin
      Item.Files := Files;
      Item.Params := Form;
   end Set_Uploads;
end Stabbypossum_HTTP_Request;
