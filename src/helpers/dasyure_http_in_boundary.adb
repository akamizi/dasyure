with Ada.Streams;
with Ada.Characters.Handling;
with Ada.Strings.Unbounded;

with Dasyure_HTTP_Fields;
with Dasyure_Base64;

with GNAT.SHA256;

with Dasyure_Form_Boundary;
with Dasyure_Log;

package body Dasyure_HTTP_In_Boundary is
   use Ada.Strings.Unbounded;
   use type Dasyure_JSON.Value_Kind;
   use type Ada.Streams.Stream_Element_Count;

   function ActivityPub_Request_Snapshot
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String) return Dasyure_JSON.Value
   is
      Result : Dasyure_JSON.Value :=
        Dasyure_JSON.Create_Object;
      Header_Map : Dasyure_JSON.Value :=
        Dasyure_JSON.Create_Object;
      Headers : constant Dasyure_HTTP_Fields.List := Dasyure_HTTP_Request.Header (Request);
      Query : constant String := Dasyure_HTTP_Request.Raw_Query (Request);
      Path : constant String := Dasyure_HTTP_Request.Raw_Path (Request);
      Request_Target : constant String :=
        Dasyure_HTTP_Request.Request_Target (Request);
      Payload_Hash : constant GNAT.SHA256.Binary_Message_Digest :=
        GNAT.SHA256.Digest (Payload);
      Payload_SHA256 : constant String :=
        Dasyure_Base64.Encode (Payload_Hash);
   begin
      Dasyure_JSON.Set_Field (Result, "method", Dasyure_HTTP_Request.Method (Request));
      Dasyure_JSON.Set_Field (Result, "uri", Request_Target);
      Dasyure_JSON.Set_Field (Result, "path", Path);
      Dasyure_JSON.Set_Field (Result, "query", Query);
      Dasyure_JSON.Set_Field (Result, "request-target", Request_Target);
      Dasyure_JSON.Set_Field (Result, "http-version", Dasyure_HTTP_Request.HTTP_Version (Request));
      Dasyure_JSON.Set_Field (Result, "content-length-value", Integer
        (Dasyure_HTTP_Request.Content_Length (Request)));
      Dasyure_JSON.Set_Field (Result, "binary-size", Integer (Dasyure_HTTP_Request.Binary_Size
        (Request)));
      Dasyure_JSON.Set_Field (Result, "payload-length", Integer (Payload'Length));
      --  The body itself never enters this ephemeral request description.
      --  Its independently computed checksum lets both Digest generations
      --  bind a verified signature to the exact bytes received.
      Dasyure_JSON.Set_Field (Result, "payload-sha256", String'(Payload_SHA256));

      --  Keep a complete, ephemeral view for signature canonicalization.
      --  The durable spool encoder rejects this nested object (and all
      --  signature/authentication fields) through its strict request-field
      --  allowlist after verification.
      for Index in 1 .. Dasyure_HTTP_Fields.Count (Headers) loop
         declare
            Raw_Name : constant String := Dasyure_HTTP_Fields.Get_Name (Headers, Index);
            Name : constant String :=
              Ada.Characters.Handling.To_Lower (Raw_Name);
         begin
            if Name /= "" and then not Dasyure_JSON.Has_Field (Header_Map, Name) then
               Dasyure_JSON.Set_Field (Header_Map, Name, Dasyure_HTTP_Fields.Get_Values (Headers,
                 Raw_Name));
            end if;
         end;
      end loop;
      Dasyure_JSON.Set_Field (Result, "headers", Header_Map);

      Dasyure_JSON.Set_Field (Result, "host",
         Dasyure_HTTP_Fields.Get_Values (Headers, "host"));
      Dasyure_JSON.Set_Field (Result, "date",
         Dasyure_HTTP_Fields.Get_Values (Headers, "date"));
      Dasyure_JSON.Set_Field (Result, "digest",
         Dasyure_HTTP_Fields.Get_Values (Headers, "digest"));
      Dasyure_JSON.Set_Field (Result, "signature",
         Dasyure_HTTP_Fields.Get_Values (Headers, "signature"));
      Dasyure_JSON.Set_Field (Result, "signature-input", Dasyure_HTTP_Fields.Get_Values (Headers,
        "signature-input"));
      Dasyure_JSON.Set_Field (Result, "authorization", Dasyure_HTTP_Fields.Get_Values (Headers,
        "authorization"));
      Dasyure_JSON.Set_Field (Result, "content-digest", Dasyure_HTTP_Fields.Get_Values (Headers,
        "content-digest"));
      Dasyure_JSON.Set_Field (Result, "content-length", Dasyure_HTTP_Fields.Get_Values (Headers,
        "content-length"));
      Dasyure_JSON.Set_Field (Result, "content-type", Dasyure_HTTP_Request.Content_Type (Request));
      Dasyure_JSON.Set_Field (Result, "accept",
         Dasyure_HTTP_Fields.Get_Values (Headers, "accept"));
      return Result;
   exception
      when others =>
         return Dasyure_JSON.Create_Null;
   end ActivityPub_Request_Snapshot;

   function Durable_ActivityPub_Request_Snapshot
     (Request : Dasyure_HTTP_Request.Data) return Dasyure_JSON.Value
   is
      Result  : Dasyure_JSON.Value :=
        Dasyure_JSON.Create_Object;
      Headers : constant Dasyure_HTTP_Fields.List := Dasyure_HTTP_Request.Header (Request);
      Path    : constant String := Dasyure_HTTP_Request.Raw_Path (Request);
      URI     : constant String :=
        Dasyure_HTTP_Request.Request_Target (Request);
   begin
      Dasyure_JSON.Set_Field (Result, "method", Dasyure_HTTP_Request.Method (Request));
      Dasyure_JSON.Set_Field (Result, "uri", URI);
      Dasyure_JSON.Set_Field (Result, "path", Path);
      Dasyure_JSON.Set_Field (Result, "host", Dasyure_HTTP_Fields.Get_Values (Headers, "host"));
      Dasyure_JSON.Set_Field (Result, "date", Dasyure_HTTP_Fields.Get_Values (Headers, "date"));
      Dasyure_JSON.Set_Field (Result, "digest", Dasyure_HTTP_Fields.Get_Values (Headers, "digest"));
      Dasyure_JSON.Set_Field (Result, "content-type", Dasyure_HTTP_Request.Content_Type (Request));
      Dasyure_JSON.Set_Field (Result, "accept", Dasyure_HTTP_Fields.Get_Values (Headers, "accept"));
      return Result;
   exception
      when others =>
         return Dasyure_JSON.Create_Null;
   end Durable_ActivityPub_Request_Snapshot;

   function Body_Length (Request : Dasyure_HTTP_Request.Data) return Natural is
      Declared_Length : constant Ada.Streams.Stream_Element_Count :=
        Dasyure_HTTP_Request.Content_Length (Request);
      Received_Length : constant Ada.Streams.Stream_Element_Count :=
        Dasyure_HTTP_Request.Binary_Size (Request);
      Length : constant Ada.Streams.Stream_Element_Count :=
        Ada.Streams.Stream_Element_Count'Max
          (Declared_Length, Received_Length);
   begin
      if Length >
        Ada.Streams.Stream_Element_Count
          (Dasyure_HTTP_In_Helpers.Max_Multipart_Length)
      then
         return Dasyure_HTTP_In_Helpers.Max_Multipart_Length + 1;
      end if;

      return Natural (Length);
   end Body_Length;

   function Check_Request_Body
     (Request     : Dasyure_HTTP_Request.Data;
      Kind        : Dasyure_HTTP_In_Helpers.Request_Body_Kind;
      Context     : String;
      Event       : String;
      Allow_Empty : Boolean := False)
      return Dasyure_HTTP_In_Helpers.Inbound_Check_Result
   is
      Content_Type : constant String := Dasyure_HTTP_Request.Content_Type (Request);
      Path         : constant String := Dasyure_HTTP_Request.URI (Request);
      Host_Header  : constant String :=
        Dasyure_HTTP_Fields.Get_Values (Dasyure_HTTP_Request.Header (Request), "host");
      Length       : constant Natural := Body_Length (Request);
      Result       : constant Dasyure_HTTP_In_Helpers.Inbound_Check_Result :=
        Dasyure_HTTP_In_Helpers.Check_Inbound_Body
          (Content_Type, Length, Kind, Allow_Empty);
   begin
      if Dasyure_HTTP_In_Helpers.Inbound_Accepted (Result) then
         Dasyure_Log.Debug_XULF
           (Context => Context,
            Event   => Event & "-accepted",
            Reason  => "presentation-accepted",
            File    => "src/helpers/dasyure_http_in_boundary.adb",
            Line    => 42,
            Site    => "xulf-09c6bda9-3a7a-488a-9814-70bc5a0ef3a5",
            Extra   =>
              Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("content-type", Content_Type)
              & Dasyure_Log.Field ("bytes", Length)
              & Dasyure_Log.Field ("host", Host_Header)
              & Dasyure_Log.Field
                ("kind",
                 Dasyure_HTTP_In_Helpers.Request_Body_Kind'Image (Kind))
              & Dasyure_Log.Field
                ("allow-empty", Boolean'Image (Allow_Empty)),
            Required_Fields =>
              "request-path,content-type,bytes,host,kind,allow-empty");
      else
         --  The client sent what this door does not take: its mistake,
         --  answered with a 4xx, not a failure here.
         Dasyure_Log.Warn_XULF
           (Context => Context,
            Event   => Event & "-rejected",
            Reason  => Dasyure_HTTP_In_Helpers.Inbound_Check_Status'Image
              (Result.Status),
            File    => "src/helpers/dasyure_http_in_boundary.adb",
            Line    => 185,
            Site    => "xulf-18f12cf2-902d-4453-8674-6e535ca3469e",
            Extra   => Dasyure_Log.Field ("request-path", Path)
              & Dasyure_Log.Field ("content-type", Content_Type)
              & Dasyure_Log.Field ("bytes", Length)
              & Dasyure_Log.Field ("kind",
                Dasyure_HTTP_In_Helpers.Request_Body_Kind'Image (Kind))
              & Dasyure_Log.Field ("host", Host_Header),
            Required_Fields => "request-path,content-type,bytes,kind,host");
      end if;

      return Result;
   exception
      when others =>
         Dasyure_Log.Error_XULF
           (Context => Context,
            Event   => Event & "-rejected",
            Reason  => "boundary-exception",
            File    => "src/helpers/dasyure_http_in_boundary.adb",
            Line    => 207,
            Site    => "xulf-c203940d-cde4-45f1-8831-5e7a284acbe2",
            Extra   =>
              Dasyure_Log.Field ("request-path", Dasyure_HTTP_Request.URI (Request)),
            Required_Fields => "request-path");
         return
           (Status =>
              Dasyure_HTTP_In_Helpers.Inbound_Bad_Content_Type);
   end Check_Request_Body;

   function Post_Parameter
     (Request                   : Dasyure_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Dasyure_JSON.Value;
      Name                      : String;
      Fallback_Request_For_Form : Boolean := True) return String
   is
      From_Request : constant String := Dasyure_HTTP_Request.Parameter (Request, Name);
      Content_Type : constant String := Dasyure_HTTP_Request.Content_Type (Request);
   begin
      if Dasyure_JSON.Kind (JSON) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (JSON, Name)
        and then Dasyure_JSON.Kind (Dasyure_JSON.Get (JSON, Name)) = Dasyure_JSON.String_Value
      then
         return String'(Dasyure_JSON.Get (JSON, Name));
      elsif Dasyure_HTTP_In_Helpers.Is_Form_Content_Type (Content_Type) then
         declare
            From_Form : constant String :=
              Dasyure_Form_Boundary.Parameter (Payload, Name);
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
     (Request                   : Dasyure_HTTP_Request.Data;
      Payload                   : String;
      JSON                      : Dasyure_JSON.Value;
      Name                      : String;
      Separator                 : Character;
      Fallback_Request_For_Form : Boolean := True) return String
   is
      use Dasyure_JSON;
      From_Request : constant String := Dasyure_HTTP_Request.Parameter (Request, Name);
      Content_Type : constant String := Dasyure_HTTP_Request.Content_Type (Request);
      Result       : Unbounded_String;
   begin
      if Dasyure_JSON.Kind (JSON) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (JSON, Name)
      then
         if Dasyure_JSON.Kind (Dasyure_JSON.Get (JSON, Name)) = Dasyure_JSON.String_Value then
            return String'(Dasyure_JSON.Get (Dasyure_JSON.Get (JSON, Name)));
         elsif Dasyure_JSON.Kind (Dasyure_JSON.Get (JSON, Name))
           = Dasyure_JSON.Array_Value
         then
            declare
               Arr           : constant Dasyure_JSON.Value
                 := Dasyure_JSON.Get (Dasyure_JSON.Get (JSON,
                 Name));
               First_Element : Boolean := True;
            begin
               for Index in 1 .. Length (Arr) loop
                  declare
                     Item : constant Dasyure_JSON.Value := Get (Arr, Index);
                  begin
                     if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
                        if not First_Element then
                           Append (Result, Separator);
                        end if;
                        First_Element := False;
                        Append (Result, String'(Dasyure_JSON.Get (Item)));
                     end if;
                  end;
               end loop;

               return To_String (Result);
            end;
         end if;
      elsif Dasyure_HTTP_In_Helpers.Is_Form_Content_Type (Content_Type) then
         declare
            From_Form : constant String :=
              Dasyure_Form_Boundary.Parameters (Payload, Name, Separator);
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
end Dasyure_HTTP_In_Boundary;
