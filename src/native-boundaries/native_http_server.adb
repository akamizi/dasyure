with Interfaces.C;
with Interfaces.C.Strings;
with System.Address_To_Access_Conversions;
with Dasyure_HTTP_Request_Gate;
with Dasyure_HTTP_Strict_Helpers;
with Dasyure_HTTP_Fields;
with Dasyure_HTTP_In_Helpers;
with Dasyure_Slow_Client_Helpers;
with Native_HTTP_Uploads;
with Native_Unbounded_Copy;
with Ada.Streams;
with Ada.Exceptions;
with Ada.Characters.Handling;
with Ada.Strings.Fixed;
with Dasyure_Log;
with Dasyure_SS_Watch;
package body Native_HTTP_Server is
   package C renames Interfaces.C;
   package CS renames Interfaces.C.Strings;
   package Replies renames Dasyure_HTTP_Response;
   package Server_Pointers is new System.Address_To_Access_Conversions (Server);
   package Header_Pointers is new System.Address_To_Access_Conversions (Dasyure_HTTP_Fields.List);
   package Size_Pointers is new System.Address_To_Access_Conversions (C.size_t);
   use Ada.Strings.Unbounded;
   use Dasyure_HTTP_Fields;
   use type System.Address;
   use type C.int;
   use type C.size_t;
   use type Replies.Data_Mode;
   use type Ada.Streams.Stream_Element_Count;
   type Admission_Callback is access function
     (Context, Connection : System.Address; Method, Target, Version : CS.chars_ptr;
      Limit : System.Address) return C.unsigned with Convention => C;
   type Dispatch_Callback is access function
     (Context, Connection : System.Address; Method, Target, Version, Data : CS.chars_ptr;
      Size : C.size_t) return C.int with Convention => C;
   type Judge_Callback is access function
     (Context : System.Address; Phase : C.int; Elapsed_MS : C.long_long;
      Received : C.unsigned_long_long; Peer : CS.chars_ptr) return C.unsigned
     with Convention => C;
   type Header_Callback is access function
     (Context : System.Address; Name, Value : CS.chars_ptr) return C.int
     with Convention => C;
   function Native_Start
     (Bound_Port : out C.unsigned_short; Dispatch : Dispatch_Callback; Admit : Admission_Callback;
      Judge : Judge_Callback; Context : System.Address; Max_Body, Max_Target : C.size_t;
      Host : System.Address; Requested_Port : C.unsigned_short;
      Shared_Listener : C.int; Connections : C.unsigned) return System.Address
     with Import, Convention => C, External_Name => "xeno_mhd_start";
   function Native_Headers
     (Connection : System.Address; Visit : Header_Callback; Context : System.Address)
      return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_headers";
   function Native_Body_Alloc (Size : C.size_t) return System.Address
     with Import, Convention => C, External_Name => "xeno_mhd_body_alloc";
   procedure Native_Body_Free (Body_Bytes : System.Address)
     with Import, Convention => C, External_Name => "xeno_mhd_body_free";
   function Native_Owned_Response
     (Body_Bytes : System.Address; Size : C.size_t) return System.Address
     with Import, Convention => C, External_Name => "xeno_mhd_owned_response";
   function Native_File_Response
     (Path : System.Address; Missing : access C.int) return System.Address
     with Import, Convention => C, External_Name => "xeno_mhd_file_response";
   procedure Native_Copy_Bytes
     (Source : CS.chars_ptr; Destination : System.Address; Offset, Size : C.size_t)
     with Import, Convention => C, External_Name => "xeno_mhd_copy_slice";
   function Native_Header (Output, Name, Value : System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_response_header";
   function Native_Send
     (Connection, Output : System.Address; Status : C.unsigned) return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_send";
   procedure Native_Free_Response (Output : System.Address)
     with Import, Convention => C, External_Name => "xeno_mhd_response_free";
   function Native_Error (Connection : System.Address; Status : C.unsigned) return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_error";
   function Native_Poll (Handle : System.Address; Wait_MS : C.int) return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_poll";
   function Native_Listener (Handle : System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_listener";
   procedure Native_Set_Wake (Handle : System.Address; Wake : C.int)
     with Import, Convention => C, External_Name => "xeno_mhd_set_wake";
   function Native_Wake_Open (Read_End, Write_End : out C.int) return C.int
     with Import, Convention => C, External_Name => "xeno_mhd_wake_open";
   procedure Native_Wake_Signal (Write_End : C.int)
     with Import, Convention => C, External_Name => "xeno_mhd_wake_signal";
   procedure Native_Wake_Close (FD : C.int)
     with Import, Convention => C, External_Name => "xeno_mhd_wake_close";
   procedure Native_Stop (Handle : System.Address)
     with Import, Convention => C, External_Name => "xeno_mhd_stop";
   function Capture_Header
     (Context : System.Address; Name, Value : CS.chars_ptr) return C.int
     with Convention => C;
   function Truncated (Text : String) return String is
     (Text (Text'First .. Text'First - 1 + Natural'Min (Text'Length, 64)));

   function Capture_Header
     (Context : System.Address; Name, Value : CS.chars_ptr) return C.int
   is
      Result : Add_Result;
      Headers : List renames Header_Pointers.To_Pointer (Context).all;
   begin
      Try_Add (Headers, CS.Value (Name), CS.Value (Value), Result);
      if Result /= Added then
         --  The request is answered 431: say which header, never its
         --  value, which may be a credential.
         Dasyure_Log.Warn_XULF
           ("http.server", "header-refused", Add_Result'Image (Result),
            "src/native-boundaries/native_http_server.adb", 1,
            "xulf-ef5c3a0f-7a64-4b6b-99de-19b72055b1dc",
            Dasyure_Log.Field
              ("name", Truncated (CS.Value (Name)))
            & Dasyure_Log.Field ("value-bytes", Natural (CS.Strlen (Value)))
            & Dasyure_Log.Field ("headers-before", Count (Headers))
            & Dasyure_Log.Field ("retry", "false"),
            "name,value-bytes,headers-before,retry");
      end if;
      return (if Result = Added then 1 else 0);
   exception
      when others => return 0;
   end Capture_Header;
   function Admit
     (Context, Connection : System.Address; Method, Target, Version : CS.chars_ptr;
      Limit : System.Address)
      return C.unsigned with Convention => C;
   function Admit
     (Context, Connection : System.Address; Method, Target, Version : CS.chars_ptr;
      Limit : System.Address)
      return C.unsigned
   is
      Headers : aliased Dasyure_HTTP_Fields.List;
      Owner : constant Server_Pointers.Object_Pointer := Server_Pointers.To_Pointer (Context);
   begin
      if Native_Headers (Connection, Capture_Header'Access, Headers'Address) = 0 then return 431; end if;
      declare
         Method_Text : constant String := CS.Value (Method);
      begin
         case Dasyure_HTTP_Request_Gate.Decide (Method_Text, CS.Value (Target), Headers) is
            when Dasyure_HTTP_Strict_Helpers.Reject_Malformed |
                 Dasyure_HTTP_Strict_Helpers.Reject_Websocket => return 400;
            when Dasyure_HTTP_Strict_Helpers.Accept_Request => null;
         end case;
         declare
            Input : constant Request := Dasyure_HTTP_Request.Build
              (Method_Text, CS.Value (Target), Headers, Null_Unbounded_String,
               Body_Uploaded => False, Version => CS.Value (Version));
            Policy_Limit : constant Natural :=
              Dasyure_HTTP_In_Helpers.Request_Body_Limit
                (Method_Text, CS.Value (Target),
                 Dasyure_HTTP_Request.Content_Type (Input),
                 To_String (Owner.Prefix));
            Limit_Bytes : constant Natural :=
              Natural'Min (Policy_Limit, Owner.Max_Body);
         begin
            if Policy_Limit = 0 then
               return 415;
            end if;
            if Limit /= System.Null_Address then
               Size_Pointers.To_Pointer (Limit).all := C.size_t (Limit_Bytes);
            end if;
            if Dasyure_HTTP_Request.Content_Length (Input) >
              Ada.Streams.Stream_Element_Count (Limit_Bytes)
            then return 413; end if;
         end;
      end;
      return 0;
   exception
      when others => return 400;
   end Admit;
   --  A connection too slow to keep is dropped, with a warning: the
   --  server defending a worker, not a fault.
   function Judge
     (Context : System.Address; Phase : C.int; Elapsed_MS : C.long_long;
      Received : C.unsigned_long_long; Peer : CS.chars_ptr) return C.unsigned
     with Convention => C;
   function Judge
     (Context : System.Address; Phase : C.int; Elapsed_MS : C.long_long;
      Received : C.unsigned_long_long; Peer : CS.chars_ptr) return C.unsigned
   is
      pragma Unreferenced (Context);
      package Slow renames Dasyure_Slow_Client_Helpers;
      use type C.long_long;
      use type C.unsigned_long_long;
      use type Slow.Verdict;
      Elapsed : constant Slow.Milliseconds :=
        (if Elapsed_MS <= 0 then 0
         elsif Elapsed_MS >= C.long_long (Slow.Milliseconds'Last)
         then Slow.Milliseconds'Last
         else Slow.Milliseconds (Elapsed_MS));
      Bytes : constant Slow.Byte_Count :=
        (if Received >= C.unsigned_long_long (Slow.Byte_Count'Last)
         then Slow.Byte_Count'Last
         else Slow.Byte_Count (Received));
      Verdict : Slow.Verdict;
   begin
      if Phase not in 0 .. Slow.Phase'Pos (Slow.Phase'Last) then
         return 0;
      end if;
      Verdict := Slow.Judge (Slow.Phase'Val (Phase), Elapsed, Bytes);
      if Verdict = Slow.Keep then
         return 0;
      end if;
      declare
         Reason : constant String :=
           Ada.Characters.Handling.To_Lower (Slow.Verdict'Image (Verdict));
         Extra : constant String :=
           Dasyure_Log.Field ("peer", CS.Value (Peer))
           & Dasyure_Log.Field
               ("phase", Ada.Characters.Handling.To_Lower
                  (Slow.Phase'Image (Slow.Phase'Val (Phase))))
           & Dasyure_Log.Field
               ("elapsed-ms", Ada.Strings.Fixed.Trim (Elapsed'Image, Ada.Strings.Left))
           & Dasyure_Log.Field
               ("received-bytes", Ada.Strings.Fixed.Trim (Bytes'Image, Ada.Strings.Left))
           & Dasyure_Log.Field ("retry", "false");
         File : constant String := "src/native-boundaries/native_http_server.adb";
         Site : constant String := "xulf-845dac37-b915-4a0f-ba77-a2e7c5e5b45a";
      begin
         --  A pooled connection left idle is what keep-alive expiry looks
         --  like, not a slow client: only the others are warnings.
         if Verdict = Slow.Idle_Too_Long then
            Dasyure_Log.Debug_XULF
              ("http.server", "slow-client-dropped", Reason, File, 1, Site,
               Extra, "peer,phase,retry");
         else
            Dasyure_Log.Warn_XULF
              ("http.server", "slow-client-dropped", Reason, File, 1, Site,
               Extra, "peer,phase,retry");
         end if;
      end;
      return C.unsigned (Slow.Verdict'Pos (Verdict));
   exception
      when others => return 0;
   end Judge;
   function Dispatch
     (Context, Connection : System.Address; Method, Target, Version, Data : CS.chars_ptr;
      Size : C.size_t) return C.int with Convention => C;
   function Dispatch
     (Context, Connection : System.Address; Method, Target, Version, Data : CS.chars_ptr;
      Size : C.size_t) return C.int
   is
      Owner : constant Server_Pointers.Object_Pointer := Server_Pointers.To_Pointer (Context);
      Headers : aliased Dasyure_HTTP_Fields.List;
      Body_Bytes : Unbounded_String;
      Output : System.Address := System.Null_Address;
      Sent : C.int;
      Multipart : Boolean;
      Uploads : Native_HTTP_Uploads.Session;
   begin
      if Owner.Process = null then
         return Native_Error (Connection, 503);
      end if;
      if Native_Headers (Connection, Capture_Header'Access, Headers'Address) = 0 then
         return Native_Error (Connection, 431);
      end if;
      Multipart := Dasyure_HTTP_In_Helpers.Is_Multipart_Content_Type (Get_Values (Headers,
        "Content-Type"));
      if Size > 0 and then not Multipart then
         declare
            Bytes : String (1 .. 4096);
            Cursor : C.size_t := 0;
         begin
            -- C.Strings.Value stops at NUL even with an explicit size.
            -- Signed bodies and binary uploads must preserve every byte.
            while Cursor < Size loop
               declare
                  Count : constant C.size_t := C.size_t'Min (Bytes'Length, Size - Cursor);
               begin
                  Native_Copy_Bytes (Data, Bytes'Address, Cursor, Count);
                  Append (Body_Bytes, Bytes (1 .. Natural (Count)));
                  Cursor := Cursor + Count;
               end;
            end loop;
         end;
      end if;
      declare
         Input : Request := Dasyure_HTTP_Request.Build
           (CS.Value (Method), CS.Value (Target), Headers, Body_Bytes, Version => CS.Value (Version),
             Received_Bytes => Natural (Size));
         Reply : Response;
         Parsed : Boolean;
      begin
         if Multipart then
            Native_HTTP_Uploads.Parse (Uploads, Input, Connection, Data, Size,
              To_String (Owner.Upload_Root), Parsed);
            if not Parsed then return Native_Error (Connection, 400); end if;
         end if;
         Reply := Owner.Process (Input);
         --  The path only: a query can carry a token.
         declare
            Path  : constant String := CS.Value (Target);
            Query : constant Natural := Ada.Strings.Fixed.Index (Path, "?");
            What  : constant String :=
              "http " & CS.Value (Method) & " "
              & (if Query = 0 then Path else Path (Path'First .. Query - 1));
         begin
            Dasyure_SS_Watch.Note (What);
         end;
         -- The application owns response-size policy (including attachments).
         -- Do not impose the prototype's 16 MiB ceiling on valid responses.
         -- Allocation failure is contained by this boundary, below.
         if Replies.Status_Code (Reply) < 200 then
            return Native_Error (Connection, 500);
         end if;
         if Replies.Mode (Reply) = Replies.File_Body then
            --  Sent from disk: the file's bytes never enter this task.
            declare
               Path : aliased C.char_array := C.To_C (Replies.File_Path (Reply));
               Missing : aliased C.int := 0;
            begin
               Output := Native_File_Response (Path'Address, Missing'Access);
               if Output = System.Null_Address then
                  if Missing /= 0 then
                     --  Removed between the handler's look and this open.
                     return Native_Error (Connection, 404);
                  end if;
                  Dasyure_Log.Error_XULF
                    (Context => "http.response",
                     Event   => "file-open-failed",
                     Reason  => "open-fstat-or-response-failed",
                     File    => "src/native-boundaries/native_http_server.adb",
                     Line    => 1,
                     Site    => "xulf-5c2e9a41-7b3d-4e86-9f10-a4d8b6c2e735",
                     Extra   =>
                       Dasyure_Log.Field ("file-path", Replies.File_Path (Reply))
                       & Dasyure_Log.Field ("retry", "true"));
                  return Native_Error (Connection, 503);
               end if;
            end;
         else
            --  Copied in slices into a buffer libmicrohttpd frees once
            --  sent, never whole onto this task's secondary stack.
            declare
               Text : constant Unbounded_String := Replies.Body_Text (Reply);
               Size : constant C.size_t := C.size_t (Length (Text));
               Bytes : constant System.Address := Native_Body_Alloc (Size);
            begin
               if Bytes /= System.Null_Address then
                  begin
                     Native_Unbounded_Copy.Copy (Text, Bytes);
                  exception
                     when others =>
                        Native_Body_Free (Bytes);
                        raise;
                  end;
                  Output := Native_Owned_Response (Bytes, Size);
               end if;
            end;
            if Output = System.Null_Address then
               Dasyure_Log.Error_XULF
                 (Context => "http.response",
                  Event   => "body-not-sent",
                  Reason  => "body-allocation-or-response-failed",
                  File    => "src/native-boundaries/native_http_server.adb",
                  Line    => 1,
                  Site    => "xulf-6b1e8d42-3a7c-4f95-9e20-c5d7a1b3f864",
                  Extra   =>
                    Dasyure_Log.Field
                      ("body-bytes", Length (Replies.Body_Text (Reply)))
                    & Dasyure_Log.Field ("retry", "true"));
               return Native_Error (Connection, 503);
            end if;
         end if;
         declare
            Headers : constant List := Replies.Header (Reply);
         begin
         for Index in 1 .. Count (Headers) loop
            declare
               Name : aliased C.char_array := C.To_C (Get_Name (Headers, Index));
               Value : aliased C.char_array := C.To_C (Get_Value (Headers, Index));
            begin
               if Native_Header (Output, Name'Address, Value'Address) = 0 then
                  Dasyure_Log.Error ("http.response rejected header name=" & Get_Name (Headers, Index));
                  Native_Free_Response (Output);
                  Output := System.Null_Address;
                  return Native_Error (Connection, 500);
               end if;
            end;
         end loop;
         end;
         Sent := Native_Send (Connection, Output, C.unsigned (Replies.Status_Code (Reply)));
      end;
      Native_Free_Response (Output);
      return Sent;
   exception
      when Error : others =>
         Native_Free_Response (Output);
         Dasyure_Log.Error ("http.dispatch exception=" & Ada.Exceptions.Exception_Information (Error));
         return Native_Error (Connection, 500);
   end Dispatch;
   procedure Start (Item : in out Server; Success : out Boolean) is
   begin
      Start (Item, null, Success);
   end Start;
   procedure Start
     (Item : in out Server; Process : Handler; Success : out Boolean;
      Max_Body_Bytes : Positive := 262_144; Upload_Root : String := "";
      Address : String := "127.0.0.1"; Listen_Port : Natural := 0;
      Shared_Listener : Integer := -1; Connection_Limit : Positive := 16;
      Prefix : String := "")
   is
      Bound_Port : C.unsigned_short;
      Host : aliased C.char_array := C.To_C (Address);
   begin
      Success := False;
      if Item.Handle /= System.Null_Address then return; end if;
      if Listen_Port > 65_535 or else Address = "" then return; end if;
      for Ch of Address loop
         if Ch = ASCII.NUL then return; end if;
      end loop;
      Item.Process := Process;
      Item.Upload_Root := To_Unbounded_String (Upload_Root);
      Item.Prefix := To_Unbounded_String (Prefix);
      Item.Max_Body := Max_Body_Bytes;
      Item.Handle := Native_Start
        (Bound_Port, Dispatch'Access, Admit'Access, Judge'Access, Item'Address,
         C.size_t (Max_Body_Bytes),
         Dasyure_HTTP_Strict_Helpers.Max_URI_Length, Host'Address,
         C.unsigned_short (Listen_Port), C.int (Shared_Listener), C.unsigned (Connection_Limit));
      Item.Bound_Port := Natural (Bound_Port);
      Success := Item.Handle /= System.Null_Address;
   end Start;
   procedure Poll (Item : in out Server; Success : out Boolean; Wait_MS : Natural := 0) is
   begin
      Success := Item.Handle /= System.Null_Address
        and then Native_Poll (Item.Handle, C.int (Wait_MS)) /= 0;
   end Poll;
   procedure Set_Wake (Item : in out Server; Read_End : Integer) is
   begin
      if Item.Handle /= System.Null_Address then
         Native_Set_Wake (Item.Handle, C.int (Read_End));
      end if;
   end Set_Wake;
   procedure Open_Wake (Read_End, Write_End : out Integer; Opened : out Boolean) is
      R, W : C.int;
   begin
      Opened := Native_Wake_Open (R, W) /= 0;
      Read_End := Integer (R);
      Write_End := Integer (W);
   end Open_Wake;
   procedure Signal_Wake (Write_End : Integer) is
   begin
      Native_Wake_Signal (C.int (Write_End));
   end Signal_Wake;
   procedure Close_Wake (FD : Integer) is
   begin
      Native_Wake_Close (C.int (FD));
   end Close_Wake;
   function Listener (Item : Server) return Integer is
     (if Item.Handle = System.Null_Address then -1 else Integer (Native_Listener (Item.Handle)));
   procedure Stop (Item : in out Server) is
   begin
      if Item.Handle /= System.Null_Address then Native_Stop (Item.Handle); end if;
      Item.Handle := System.Null_Address;
      Item.Bound_Port := 0;
      Item.Process := null;
   end Stop;
   function Port (Item : Server) return Natural is (Item.Bound_Port);
   overriding procedure Finalize (Item : in out Server) is
   begin
      Stop (Item);
   end Finalize;
end Native_HTTP_Server;
