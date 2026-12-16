with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Dasyure_HTTP_Fields;
with Dasyure_HTTP_Messages;
with Native_GZip;

with Dasyure_Compression_Helpers;
with Dasyure_Log;

package body Dasyure_HTTP_Compression is
   use Ada.Strings.Unbounded;
   use type Dasyure_HTTP_Response.Data_Mode;
   Compression_Level : constant Integer := 9;

   function Finalize
     (Request  : Dasyure_HTTP_Request.Data;
      Response : Dasyure_HTTP_Response.Data) return Dasyure_HTTP_Response.Data
   is
      Content_Type : constant String := Dasyure_HTTP_Response.Content_Type (Response);
      Mode         : constant Dasyure_HTTP_Response.Data_Mode :=
        Dasyure_HTTP_Response.Mode (Response);
      Existing_Encoding : constant String :=
        Dasyure_HTTP_Response.Header (Response, Dasyure_HTTP_Messages.Content_Encoding_Token);
      Accept_Encoding : constant String := Dasyure_HTTP_Request.Accept_Encoding (Request);
      Compressible : constant Boolean :=
        Dasyure_Compression_Helpers.Is_Compressible_Content_Type
          (Content_Type);
      Message_Response : constant Boolean := Mode = Dasyure_HTTP_Response.Message;
      Already_Encoded  : constant Boolean := Existing_Encoding /= "";
      GZip_Supported   : Boolean := False;
      Accept_Encoding_Valid : Boolean := True;

      function Decision_Fields
        (Source_Bytes     : Integer;
         Compressed_Bytes : Integer;
         Applied          : Boolean;
         Varied           : Boolean) return String
      is
      begin
         return
           Dasyure_Log.Field ("method", Dasyure_HTTP_Request.Method (Request))
           & Dasyure_Log.Field ("uri", Dasyure_HTTP_Request.URI (Request))
           & Dasyure_Log.Field
               ("status", Dasyure_HTTP_Messages.Image
                  (Dasyure_HTTP_Response.Status_Code (Response)))
           & Dasyure_Log.Field
               ("response-mode", Dasyure_HTTP_Response.Data_Mode'Image (Mode))
           & Dasyure_Log.Field ("content-type", Content_Type)
           & Dasyure_Log.Field ("accept-encoding", Accept_Encoding)
           & Dasyure_Log.Field
               ("accept-encoding-valid", Boolean'Image
                  (Accept_Encoding_Valid))
           & Dasyure_Log.Field
               ("gzip-supported", Boolean'Image (GZip_Supported))
           & Dasyure_Log.Field
               ("compressible", Boolean'Image (Compressible))
           & Dasyure_Log.Field
               ("existing-content-encoding", Existing_Encoding)
           & Dasyure_Log.Field
               ("compression-level", Integer (Compression_Level))
           & Dasyure_Log.Field ("source-bytes", Source_Bytes)
           & Dasyure_Log.Field ("compressed-bytes", Compressed_Bytes)
           & Dasyure_Log.Field ("applied", Boolean'Image (Applied))
           & Dasyure_Log.Field ("varied", Boolean'Image (Varied));
      end Decision_Fields;

      Required_Decision_Fields : constant String :=
        "method,uri,status,response-mode,content-type,accept-encoding,"
        & "accept-encoding-valid,gzip-supported,compressible,"
        & "existing-content-encoding,compression-level,source-bytes,"
        & "compressed-bytes,applied,varied";

      function With_Vary_Accept_Encoding
        (Input : Dasyure_HTTP_Response.Data) return Dasyure_HTTP_Response.Data
      is
         Result : Dasyure_HTTP_Response.Data := Input;
         Vary   : constant String := Dasyure_HTTP_Response.Header (Result, "Vary");
      begin
         if not Dasyure_Compression_Helpers.Header_Contains_Token
           (Vary, "Accept-Encoding")
         then
            Dasyure_HTTP_Response.Add_Header (Result, "Vary", "Accept-Encoding");
         end if;

         return Result;
      end With_Vary_Accept_Encoding;
   begin
      if not Compressible or else not Message_Response then
         Dasyure_Log.Debug_XULF
           (Context => "http.compression",
            Event   => "skipped",
            Reason  =>
              (if not Compressible then "content-type-not-compressible"
               else "response-has-no-memory-body"),
            File    => "src/http/dasyure_http_compression.adb",
            Line    => 164,
            Site    => "xulf-0d14ab57-5d87-43db-8793-9c04f5fc9f24",
            Extra   => Decision_Fields
              (Source_Bytes     =>
                 Integer (Dasyure_HTTP_Response.Content_Length (Response)),
               Compressed_Bytes => 0,
               Applied          => False,
               Varied           => False),
            Required_Fields => Required_Decision_Fields);
         return Response;
      end if;

      declare
         Varied_Response : constant Dasyure_HTTP_Response.Data :=
           With_Vary_Accept_Encoding (Response);
      begin
         if Already_Encoded then
            Dasyure_Log.Debug_XULF
              (Context => "http.compression",
               Event   => "skipped",
               Reason  => "response-already-content-encoded",
               File    => "src/http/dasyure_http_compression.adb",
               Line    => 188,
               Site    => "xulf-202e3b0e-ddf5-43a8-b404-cf6bed96b9a4",
               Extra   => Decision_Fields
                 (Source_Bytes     =>
                    Integer (Dasyure_HTTP_Response.Content_Length (Response)),
                  Compressed_Bytes => 0,
                  Applied          => False,
                  Varied           => False),
               Required_Fields => Required_Decision_Fields);
            return Response;
         end if;

         begin
            GZip_Supported :=
              Dasyure_Compression_Helpers.Accepts_GZip (Accept_Encoding);
         exception
            when others =>
               Accept_Encoding_Valid := False;
               GZip_Supported := False;
         end;

         if not GZip_Supported then
            Dasyure_Log.Debug_XULF
              (Context => "http.compression",
               Event   => "identity-selected",
               Reason  =>
                 (if Accept_Encoding_Valid then "gzip-not-accepted"
                  else "invalid-accept-encoding"),
               File    => "src/http/dasyure_http_compression.adb",
               Line    => 215,
               Site    => "xulf-890a5ae0-d2a5-497e-a86e-5c1c514f46aa",
               Extra   => Decision_Fields
                 (Source_Bytes     =>
                    Integer (Dasyure_HTTP_Response.Content_Length (Response)),
                  Compressed_Bytes => 0,
                  Applied          => False,
                  Varied           => True),
               Required_Fields => Required_Decision_Fields);
            return Varied_Response;
         end if;

         declare
            Compressed : Unbounded_String;
         begin
            --  From the body itself, in slices: never a whole copy of it
            --  on this task's secondary stack.
            Compressed := Native_GZip.Compress_Max
              (Dasyure_HTTP_Response.Body_Text (Response));

            declare
               Result : Dasyure_HTTP_Response.Data :=
                 Dasyure_HTTP_Response.Build
                   (Content_Type  => Content_Type,
                    UString_Message => Compressed,
                    Status_Code   => Dasyure_HTTP_Response.Status_Code (Response));
               Original_Headers : constant Dasyure_HTTP_Fields.List :=
                 Dasyure_HTTP_Response.Header (Varied_Response);
               Compressed_Length : constant Integer := Length (Compressed);
            begin
               Dasyure_HTTP_Response.Set_Headers (Result, Original_Headers);
               Dasyure_HTTP_Response.Set_Content_Length (Result);
               Dasyure_HTTP_Response.Update_Header
                 (Result, Dasyure_HTTP_Messages.Content_Encoding_Token, "gzip");
               Compressed := Null_Unbounded_String;

               Dasyure_Log.Debug_XULF
                 (Context => "http.compression",
                  Event   => "applied",
                  Reason  => "gzip-negotiated-and-compressed",
                  File    => "src/http/dasyure_http_compression.adb",
                  Line    => 257,
                  Site    => "xulf-02f19a0a-3d89-459a-a552-e803b6ecef4d",
                  Extra   => Decision_Fields
                    (Source_Bytes     =>
                       Integer (Dasyure_HTTP_Response.Content_Length (Response)),
                     Compressed_Bytes => Compressed_Length,
                     Applied          => True,
                     Varied           => True),
                  Required_Fields => Required_Decision_Fields);
               return Result;
            exception
               when others =>
                  Compressed := Null_Unbounded_String;
                  raise;
            end;
         exception
            when Error : others =>
               Compressed := Null_Unbounded_String;
               Dasyure_Log.Debug_XULF
                 (Context => "http.compression",
                  Event   => "fallback",
                  Reason  => "gzip-compression-exception",
                  File    => "src/http/dasyure_http_compression.adb",
                  Line    => 283,
                  Site    => "xulf-8d86dd25-0674-4908-826e-e4417f53f6a6",
                  Extra   =>
                    Dasyure_Log.Field
                      ("method", Dasyure_HTTP_Request.Method (Request))
                    & Dasyure_Log.Field ("uri", Dasyure_HTTP_Request.URI (Request))
                    & Dasyure_Log.Field
                        ("status", Dasyure_HTTP_Messages.Image
                           (Dasyure_HTTP_Response.Status_Code (Response)))
                    & Dasyure_Log.Field ("content-type", Content_Type)
                    & Dasyure_Log.Field
                        ("accept-encoding", Accept_Encoding)
                    & Dasyure_Log.Field
                        ("compression-level", Integer (Compression_Level))
                    & Dasyure_Log.Field
                        ("exception", Ada.Exceptions.Exception_Name (Error))
                    & Dasyure_Log.Field ("applied", "false")
                    & Dasyure_Log.Field ("varied", "true"),
                  Required_Fields =>
                    "method,uri,status,content-type,accept-encoding,"
                    & "compression-level,exception,applied,varied");
               return Varied_Response;
         end;
      end;
   end Finalize;
end Dasyure_HTTP_Compression;
