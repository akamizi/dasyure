with Interfaces.C;
with Ada.Strings.Fixed;
with HTTP_Limits;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.IO_Exceptions;

package body Native_HTTP_Client is
   package C renames Interfaces.C;
   use type C.size_t;
   use type System.Address;
   procedure Destroy (Handle : System.Address)
     with Import, Convention => C, External_Name => "xeno_http_stream_close";
   function Read_Stream
     (Handle, Bytes : System.Address; Capacity : C.size_t; Last : out C.size_t)
      return C.int
     with Import, Convention => C, External_Name => "xeno_http_stream_read";
   procedure Close (Item : in out Stream) is
   begin
      Destroy (Item.Handle);
      Item.Handle := System.Null_Address;
   end Close;
   overriding procedure Finalize (Item : in out Stream) is
   begin
      Close (Item);
   end Finalize;
   procedure Read_Some
     (Item : in out Stream; Data : out Ada.Streams.Stream_Element_Array;
      Last : out Ada.Streams.Stream_Element_Offset)
   is
      use type Ada.Streams.Stream_Element_Offset;
      use type C.int;
      Count : C.size_t := 0;
      Code : C.int;
   begin
      Last := Data'First - 1;
      if Data'Length = 0 then return; end if;
      Code := Read_Stream (Item.Handle, Data'Address, Data'Length, Count);
      if Code /= 0 or else Count > Data'Length then
         raise Ada.IO_Exceptions.Data_Error with "native HTTP stream read failed";
      end if;
      Last := Data'First + Ada.Streams.Stream_Element_Offset (Count) - 1;
   end Read_Some;
   function Perform
     (Host, Target, IP, Content_Type, Header_Block : C.char_array;
      Port, TLS, Verb, Timeout_MS : C.int;
      Body_Data : System.Address; Body_Length : C.size_t;
      Output : System.Address; Capacity : C.size_t;
      Last : out C.size_t; HTTP_Status : out C.int;
      Header_Output : System.Address; Header_Capacity : C.size_t;
      Header_Last : out C.size_t; Stream_Result : System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_http_request";
   function Image (Value : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (Value), Ada.Strings.Both));
   procedure Request_Resolved
     (Host, Target, IP : String; Address_Allowed : Boolean; Port : Positive;
      TLS : Boolean; Verb : Method; Body_Data : String;
      Content_Type : String; Timeout_MS : Natural;
      Output : out String; Last : out Natural; HTTP_Status : out Natural;
      Status : out Result;
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      Response_Headers : access Stabbypossum_HTTP_Fields.List := null;
      Sink : access Stream'Class := null)
   is
      Count : C.size_t := 0;
      Code, HTTP_Code : C.int := 0;
      Header_Block : Unbounded_String;
      Header_Buffer : String (1 .. 65_536);
      Header_Last : C.size_t := 0;
      Parsed : Stabbypossum_HTTP_Fields.List;
      Parsed_Result : Stabbypossum_HTTP_Fields.Add_Result;
      use type Stabbypossum_HTTP_Fields.Add_Result;
   begin
      --  The buffer is not pre-filled: callers read Output (1 .. Last) only, and
      --  zeroing megabytes per call was half of the process's CPU time.
      
      Last := 0;
      HTTP_Status := 0;
      Status := Invalid_Input;
      if Sink /= null then
         Close (Sink.all);
         if Verb /= Get then return; end if;
      end if;
      if Response_Headers /= null then
         Stabbypossum_HTTP_Fields.Clear (Response_Headers.all);
      end if;
      if not HTTP_Limits.Host_OK (Host) or else not HTTP_Limits.Target_OK (Target)
        or else (Content_Type /= "" and then not HTTP_Limits.Field_OK (Content_Type))
        or else Port > 65_535
        or else (Verb /= Post and then Body_Data'Length /= 0)
      then return; end if;
      -- Headers have already passed the single transport-neutral field gate.
      -- Preserve order and exact values (notably signed HTTP fields).
      if Stabbypossum_HTTP_Fields.Wire_Bytes (Headers) > 65_536 then return; end if;
      for Index in 1 .. Stabbypossum_HTTP_Fields.Count (Headers) loop
         Append (Header_Block, Stabbypossum_HTTP_Fields.Get_Name (Headers, Index)
           & ": " & Stabbypossum_HTTP_Fields.Get_Value (Headers, Index) & ASCII.LF);
      end loop;
      if not Address_Allowed
      then Status := Forbidden_Address; return; end if;
      Code := Perform
        (C.To_C (Host), C.To_C (Target),
         C.To_C (IP),
         C.To_C (if Stabbypossum_HTTP_Fields.Occurrences (Headers, "content-type") = 0
                 then Content_Type else ""),
         C.To_C (To_String (Header_Block)), C.int (Port), Boolean'Pos (TLS),
         Method'Pos (Verb), C.int (Timeout_MS), Body_Data'Address,
         C.size_t (Body_Data'Length), Output'Address, C.size_t (Output'Length),
         Count, HTTP_Code, Header_Buffer'Address, Header_Buffer'Length, Header_Last,
         (if Sink = null then System.Null_Address else Sink.Handle'Address));
      case Code is
         when 0 => Status := OK;
         when 1 => Status := Timed_Out;
         when 2 => Status := TLS_Error;
         when 3 => Status := Response_Too_Large;
         when 4 => Status := Transport_Error;
         when others => Status := Internal_Error;
      end case;
      if Status = OK and then Count <= C.size_t (Output'Length)
        and then HTTP_Code in 100 .. 599
        and then Header_Last <= Header_Buffer'Length
      then
         Stabbypossum_HTTP_Fields.Parse_Response
           (Header_Buffer (1 .. Natural (Header_Last)), Parsed, Parsed_Result);
         if Parsed_Result /= Stabbypossum_HTTP_Fields.Added then
            if Sink /= null then Close (Sink.all); end if;
            Status := Transport_Error;
            Output (Output'First .. Output'First - 1
                    + Natural'Min (Natural (Count), Output'Length)) :=
              [others => Character'Val (0)];
            return;
         end if;
         if Response_Headers /= null then Response_Headers.all := Parsed; end if;
         Last := Natural (Count);
         HTTP_Status := Natural (HTTP_Code);
      else
         if Sink /= null then Close (Sink.all); end if;
         if Status = OK then Status := Internal_Error; end if;
         Output (Output'First .. Output'First - 1
                 + Natural'Min (Natural (Count), Output'Length)) :=
           [others => Character'Val (0)];
      end if;
   exception
      when others =>
         if Sink /= null then Close (Sink.all); end if;
         Last := 0;
         HTTP_Status := 0;
         Status := Internal_Error;
         Output (Output'First .. Output'First - 1
                 + Natural'Min (Natural (Count), Output'Length)) :=
           [others => Character'Val (0)];
         if Response_Headers /= null then
            Stabbypossum_HTTP_Fields.Clear (Response_Headers.all);
         end if;
   end Request_Resolved;

   procedure Request
     (Host, Target : String; Address : IPv4; Port : Positive;
      TLS : Boolean; Verb : Method; Body_Data : String;
      Content_Type : String; Timeout_MS : Natural;
      Output : out String; Last : out Natural; HTTP_Status : out Natural;
      Status : out Result; Allow_Test_Loopback : Boolean := False;
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      Response_Headers : access Stabbypossum_HTTP_Fields.List := null;
      Sink : access Stream'Class := null)
   is
      package Safety renames Stabbypossum_IP_Safety_Helpers;
   begin
      Request_Resolved
        (Host, Target, Image (Address (1)) & "." & Image (Address (2)) & "."
           & Image (Address (3)) & "." & Image (Address (4)),
         not Safety.Is_Blocked_IPv4 (Address (1), Address (2), Address (3), Address (4))
           or else (Allow_Test_Loopback and then Safety.Is_Loopback_IPv4 (Address (1))),
         Port, TLS, Verb, Body_Data, Content_Type, Timeout_MS,
         Output, Last, HTTP_Status, Status, Headers, Response_Headers, Sink);
   end Request;

   procedure Request_IPv6
     (Host, Target : String; Address : IPv6; Port : Positive;
      TLS : Boolean; Verb : Method; Body_Data : String;
      Content_Type : String; Timeout_MS : Natural;
      Output : out String; Last : out Natural; HTTP_Status : out Natural;
      Status : out Result; Allow_Test_Loopback : Boolean := False;
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      Response_Headers : access Stabbypossum_HTTP_Fields.List := null;
      Sink : access Stream'Class := null)
   is
      package Safety renames Stabbypossum_IP_Safety_Helpers;
      Hex : constant String := "0123456789abcdef";
      IP : String (1 .. 41);
      Cursor : Positive := 2;
   begin
      IP (1) := '[';
      for Index in Address'Range loop
         IP (Cursor) := Hex (Address (Index) / 16 + 1);
         IP (Cursor + 1) := Hex (Address (Index) mod 16 + 1);
         Cursor := Cursor + 2;
         if Index mod 2 = 0 and then Index /= Address'Last then
            IP (Cursor) := ':';
            Cursor := Cursor + 1;
         end if;
      end loop;
      IP (Cursor) := ']';
      Request_Resolved
        (Host, Target, IP, not Safety.Is_Blocked_IPv6 (Address)
           or else (Allow_Test_Loopback and then Safety.Is_Loopback_IPv6 (Address)),
         Port, TLS, Verb, Body_Data, Content_Type, Timeout_MS,
         Output, Last, HTTP_Status, Status, Headers, Response_Headers, Sink);
   end Request_IPv6;
end Native_HTTP_Client;
