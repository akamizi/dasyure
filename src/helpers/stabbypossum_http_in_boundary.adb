with Ada.Streams;
with Ada.Characters.Handling;
with Ada.Strings.Unbounded;

with Stabbypossum_HTTP_Fields;
with Stabbypossum_Base64;

with GNAT.SHA256;

with Stabbypossum_Form_Boundary;
with Stabbypossum_Log;

package body Stabbypossum_HTTP_In_Boundary is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_JSON.Value_Kind;
   use type Ada.Streams.Stream_Element_Count;

   function ActivityPub_Request_Snapshot
     (Request : Stabbypossum_HTTP_Request.Data;
      Payload : String) return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Create_Object;
      Header_Map : Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Create_Object;
      Headers : constant Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Request.Header (Request);
      Query : constant String := Stabbypossum_HTTP_Request.Raw_Query (Request);
      Path : constant String := Stabbypossum_HTTP_Request.Raw_Path (Request);
      Request_Target : constant String :=
        Stabbypossum_HTTP_Request.Request_Target (Request);
      Payload_Hash : constant GNAT.SHA256.Binary_Message_Digest :=
        GNAT.SHA256.Digest (Payload);
      Payload_SHA256 : constant String :=
        Stabbypossum_Base64.Encode (Payload_Hash);
   begin
      Stabbypossum_JSON.Set_Field (Result, "method", Stabbypossum_HTTP_Request.Method (Request));
      Stabbypossum_JSON.Set_Field (Result, "uri", Request_Target);
      Stabbypossum_JSON.Set_Field (Result, "path", Path);
      Stabbypossum_JSON.Set_Field (Result, "query", Query);
      Stabbypossum_JSON.Set_Field (Result, "request-target", Request_Target);
      Stabbypossum_JSON.Set_Field (Result, "http-version", Stabbypossum_HTTP_Request.HTTP_Version (Request));
      Stabbypossum_JSON.Set_Field (Result, "content-length-value", Integer
        (Stabbypossum_HTTP_Request.Content_Length (Request)));
      Stabbypossum_JSON.Set_Field (Result, "binary-size", Integer (Stabbypossum_HTTP_Request.Binary_Size
        (Request)));
      Stabbypossum_JSON.Set_Field (Result, "payload-length", Integer (Payload'Length));
      --  The body itself never enters this ephemeral request description.
      --  Its independently computed checksum lets both Digest generations
      --  bind a verified signature to the exact bytes received.
      Stabbypossum_JSON.Set_Field (Result, "payload-sha256", String'(Payload_SHA256));

      --  Keep a complete, ephemeral view for signature canonicalization.
      --  The durable spool encoder rejects this nested object (and all
      --  signature/authentication fields) through its strict request-field
      --  allowlist after verification.
      for Index in 1 .. Stabbypossum_HTTP_Fields.Count (Headers) loop
         declare
            Raw_Name : constant String := Stabbypossum_HTTP_Fields.Get_Name (Headers, Index);
            Name : constant String :=
              Ada.Characters.Handling.To_Lower (Raw_Name);
         begin
            if Name /= "" and then not Stabbypossum_JSON.Has_Field (Header_Map, Name) then
               Stabbypossum_JSON.Set_Field (Header_Map, Name, Stabbypossum_HTTP_Fields.Get_Values (Headers,
                 Raw_Name));
            end if;
         end;
      end loop;
      Stabbypossum_JSON.Set_Field (Result, "headers", Header_Map);

      Stabbypossum_JSON.Set_Field (Result, "host",
         Stabbypossum_HTTP_Fields.Get_Values (Headers, "host"));
      Stabbypossum_JSON.Set_Field (Result, "date",
         Stabbypossum_HTTP_Fields.Get_Values (Headers, "date"));
      Stabbypossum_JSON.Set_Field (Result, "digest",
         Stabbypossum_HTTP_Fields.Get_Values (Headers, "digest"));
      Stabbypossum_JSON.Set_Field (Result, "signature",
         Stabbypossum_HTTP_Fields.Get_Values (Headers, "signature"));
      Stabbypossum_JSON.Set_Field (Result, "signature-input", Stabbypossum_HTTP_Fields.Get_Values (Headers,
        "signature-input"));
      Stabbypossum_JSON.Set_Field (Result, "authorization", Stabbypossum_HTTP_Fields.Get_Values (Headers,
        "authorization"));
      Stabbypossum_JSON.Set_Field (Result, "content-digest", Stabbypossum_HTTP_Fields.Get_Values (Headers,
        "content-digest"));
      Stabbypossum_JSON.Set_Field (Result, "content-length", Stabbypossum_HTTP_Fields.Get_Values (Headers,
        "content-length"));
      Stabbypossum_JSON.Set_Field (Result, "content-type", Stabbypossum_HTTP_Request.Content_Type (Request));
      Stabbypossum_JSON.Set_Field (Result, "accept",
         Stabbypossum_HTTP_Fields.Get_Values (Headers, "accept"));
      return Result;
   exception
      when others =>
         return Stabbypossum_JSON.Create_Null;
   end ActivityPub_Request_Snapshot;

   function Durable_ActivityPub_Request_Snapshot
     (Request : Stabbypossum_HTTP_Request.Data) return Stabbypossum_JSON.Value
   is
      Result  : Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Create_Object;
      Headers : constant Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Request.Header (Request);
      Path    : constant String := Stabbypossum_HTTP_Request.Raw_Path (Request);
      URI     : constant String :=
        Stabbypossum_HTTP_Request.Request_Target (Request);
   begin
      Stabbypossum_JSON.Set_Field (Result, "method", Stabbypossum_HTTP_Request.Method (Request));
      Stabbypossum_JSON.Set_Field (Result, "uri", URI);
      Stabbypossum_JSON.Set_Field (Result, "path", Path);
      Stabbypossum_JSON.Set_Field (Result, "host", Stabbypossum_HTTP_Fields.Get_Values (Headers, "host"));
      Stabbypossum_JSON.Set_Field (Result, "date", Stabbypossum_HTTP_Fields.Get_Values (Headers, "date"));
      Stabbypossum_JSON.Set_Field (Result, "digest", Stabbypossum_HTTP_Fields.Get_Values (Headers, "digest"));
      Stabbypossum_JSON.Set_Field (Result, "content-type", Stabbypossum_HTTP_Request.Content_Type (Request));
      Stabbypossum_JSON.Set_Field (Result, "accept", Stabbypossum_HTTP_Fields.Get_Values (Headers, "accept"));
      return Result;
   exception
      when others =>
         return Stabbypossum_JSON.Create_Null;
   end Durable_ActivityPub_Request_Snapshot;

   function Body_Length (Request : Stabbypossum_HTTP_Request.Data) return Natural is
      Declared_Length : constant Ada.Streams.Stream_Element_Count :=
        Stabbypossum_HTTP_Request.Content_Length (Request);
      Received_Length : constant Ada.Streams.Stream_Element_Count :=
        Stabbypossum_HTTP_Request.Binary_Size (Request);
      Length : constant Ada.Streams.Stream_Element_Count :=
        Ada.Streams.Stream_Element_Count'Max
          (Declared_Length, Received_Length);
   begin
      if Length >
        Ada.Streams.Stream_Element_Count
          (Stabbypossum_HTTP_In_Helpers.Max_Multipart_Length)
      then
         return Stabbypossum_HTTP_In_Helpers.Max_Multipart_Length + 1;
      end if;

      return Natural (Length);
   end Body_Length;

   function Check_Request_Body
     (Request     : Stabbypossum_HTTP_Request.Data;
      Kind        : Stabbypossum_HTTP_In_Helpers.Request_Body_Kind;
      Context     : String;
      Event       : String;
      Allow_Empty : Boolean := False)
      return Stabbypossum_HTTP_In_Helpers.Inbound_Check_Result
   is
      Content_Type : constant String := Stabbypossum_HTTP_Request.Content_Type (Request);
      Path         : constant String := Stabbypossum_HTTP_Request.URI (Request);
      Host_Header  : constant String :=
        Stabbypossum_HTTP_Fields.Get_Values (Stabbypossum_HTTP_Request.Header (Request), "host");
      Length       : constant Natural := Body_Length (Request);
      Result       : constant Stabbypossum_HTTP_In_Helpers.Inbound_Check_Result :=
        Stabbypossum_HTTP_In_Helpers.Check_Inbound_Body
          (Content_Type, Length, Kind, Allow_Empty);
   begin
      if Stabbypossum_HTTP_In_Helpers.Inbound_Accepted (Result) then
         Stabbypossum_Log.Debug_XULF
           (Context => Context,
            Event   => Event & "-accepted",
            Reason  => "presentation-accepted",
            File    => "src/helpers/stabbypossum_http_in_boundary.adb",
            Line    => 42,
            Site    => "xulf-09c6bda9-3a7a-488a-9814-70bc5a0ef3a5",
            Extra   =>
              Stabbypossum_Log.Field ("request-path", Path)
              & Stabbypossum_Log.Field ("content-type", Content_Type)
              & Stabbypossum_Log.Field ("bytes", Length)
              & Stabbypossum_Log.Field ("host", Host_Header)
              & Stabbypossum_Log.Field
                ("kind",
                 Stabbypossum_HTTP_In_Helpers.Request_Body_Kind'Image (Kind))
              & Stabbypossum_Log.Field
                ("allow-empty", Boolean'Image (Allow_Empty)),
            Required_Fields =>
              "request-path,content-type,bytes,host,kind,allow-empty");
      else
         --  The client sent what this door does not take: its mistake,
         --  answered with a 4xx, not a failure here.
         Stabbypossum_Log.Warn_XULF
           (Context => Context,
            Event   => Event & "-rejected",
            Reason  => Stabbypossum_HTTP_In_Helpers.Inbound_Check_Status'Image
              (Result.Status),
            File    => "src/helpers/stabbypossum_http_in_boundary.adb",
            Line    => 185,
            Site    => "xulf-18f12cf2-902d-4453-8674-6e535ca3469e",
            Extra   => Stabbypossum_Log.Field ("request-path", Path)
              & Stabbypossum_Log.Field ("content-type", Content_Type)
              & Stabbypossum_Log.Field ("bytes", Length)
              & Stabbypossum_Log.Field ("kind",
                Stabbypossum_HTTP_In_Helpers.Request_Body_Kind'Image (Kind))
              & Stabbypossum_Log.Field ("host", Host_Header),
            Required_Fields => "request-path,content-type,bytes,kind,host");
      end if;

      return Result;
   exception
      when others =>
         Stabbypossum_Log.Error_XULF
           (Context => Context,
            Event   => Event & "-rejected",
            Reason  => "boundary-exception",
            File    => "src/helpers/stabbypossum_http_in_boundary.adb",
            Line    => 207,
            Site    => "xulf-c203940d-cde4-45f1-8831-5e7a284acbe2",
            Extra   =>
              Stabbypossum_Log.Field ("request-path", Stabbypossum_HTTP_Request.URI (Request)),
            Required_Fields => "request-path");
         return
           (Status =>
              Stabbypossum_HTTP_In_Helpers.Inbound_Bad_Content_Type);
   end Check_Request_Body;

   function Post_Parameter
     (Request                   : Stabbypossum_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Stabbypossum_JSON.Value;
      Name                      : String;
      Fallback_Request_For_Form : Boolean := True) return String
   is
      From_Request : constant String := Stabbypossum_HTTP_Request.Parameter (Request, Name);
      Content_Type : constant String := Stabbypossum_HTTP_Request.Content_Type (Request);
   begin
      if Stabbypossum_JSON.Kind (JSON) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (JSON, Name)
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (JSON, Name)) = Stabbypossum_JSON.String_Value
      then
         return String'(Stabbypossum_JSON.Get (JSON, Name));
      elsif Stabbypossum_HTTP_In_Helpers.Is_Form_Content_Type (Content_Type) then
         declare
            From_Form : constant String :=
              Stabbypossum_Form_Boundary.Parameter (Payload, Name);
         begin
            if From_Form /= "" then
               return From_Form;
            elsif Fallback_Request_For_Form and then From_Request /= "" then
               return From_Request;
            end if;
         end;
      elsif From_Request /= "" then
         return From_Request;
      end if;

      return "";
   exception
      when others =>
         return "";
   end Post_Parameter;

   function Post_Parameters
     (Request                   : Stabbypossum_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Stabbypossum_JSON.Value;
      Name                      : String;
      Separator                 : Character;
      Fallback_Request_For_Form : Boolean := True) return String
   is
      use Stabbypossum_JSON;
      From_Request : constant String := Stabbypossum_HTTP_Request.Parameter (Request, Name);
      Content_Type : constant String := Stabbypossum_HTTP_Request.Content_Type (Request);
      Result       : Unbounded_String;
   begin
      if Stabbypossum_JSON.Kind (JSON) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (JSON, Name)
      then
         if Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (JSON, Name)) = Stabbypossum_JSON.String_Value then
            return String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (JSON, Name)));
         elsif Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (JSON, Name))
           = Stabbypossum_JSON.Array_Value
         then
            declare
               Arr           : constant Stabbypossum_JSON.Value
                 := Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (JSON,
                 Name));
               First_Element : Boolean := True;
            begin
               for Index in 1 .. Length (Arr) loop
                  declare
                     Item : constant Stabbypossum_JSON.Value := Get (Arr, Index);
                  begin
                     if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                        if not First_Element then
                           Append (Result, Separator);
                        end if;
                        First_Element := False;
                        Append (Result, String'(Stabbypossum_JSON.Get (Item)));
                     end if;
                  end;
               end loop;

               return To_String (Result);
            end;
         end if;
      elsif Stabbypossum_HTTP_In_Helpers.Is_Form_Content_Type (Content_Type) then
         declare
            From_Form : constant String :=
              Stabbypossum_Form_Boundary.Parameters (Payload, Name, Separator);
         begin
            if From_Form /= "" then
               return From_Form;
            elsif Fallback_Request_For_Form and then From_Request /= "" then
               return From_Request;
            end if;
         end;
      elsif From_Request /= "" then
         return From_Request;
      end if;

      return "";
   exception
      when others =>
         return "";
   end Post_Parameters;
end Stabbypossum_HTTP_In_Boundary;
