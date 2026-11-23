with Stabbypossum_IP_Safety_Helpers;
with Stabbypossum_HTTP_Fields;
with Ada.Finalization;
with Ada.Strings.Unbounded;
with Ada.Streams;
with System;

package Native_HTTP_Client is
   type Method is (Get, Head, Post);
   type Result is (OK, Invalid_Input, Forbidden_Address, Timed_Out,
                  TLS_Error, Transport_Error, Response_Too_Large, Internal_Error);
   --  A server that took the request and says nothing is given up on
   --  after this many milliseconds, whatever the caller's deadline (the
   --  constant lives in curl_bridge.c; logs name both limits).
   function First_Byte_Timeout_MS return Long_Integer
     with Import, Convention => C,
          External_Name => "xeno_http_first_byte_timeout_ms";
   --  The CA bundle read once for every TLS request (curl_bridge.c):
   --  0 before the first request, 1 loaded, 2 not loaded (each request
   --  then reads it itself).
   function CA_Store_State return Integer
     with Import, Convention => C,
          External_Name => "xeno_http_ca_store_state";
   type IPv4 is array (1 .. 4) of Stabbypossum_IP_Safety_Helpers.Octet;
   subtype IPv6 is Stabbypossum_IP_Safety_Helpers.IPv6_Octets;
   type Stream is new Ada.Finalization.Limited_Controlled with private;
   procedure Close (Item : in out Stream);
   procedure Read_Some
     (Item : in out Stream; Data : out Ada.Streams.Stream_Element_Array;
      Last : out Ada.Streams.Stream_Element_Offset);
   --  Caller resolves a hostname once, supplies that actual destination.
   --  No hidden DNS lookup, redirect or proxy.
   --  Output capacity is the caller's existing payload policy, not a second
   --  hard-coded limit. Timeout_MS = 0 disables the total transfer deadline.
   procedure Request
     (Host, Target : String; Address : IPv4; Port : Positive;
      TLS : Boolean; Verb : Method; Body_Data : String;
      Content_Type : String; Timeout_MS : Natural;
      Output : out String; Last : out Natural; HTTP_Status : out Natural;
      Status : out Result; Allow_Test_Loopback : Boolean := False;
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      Response_Headers : access Stabbypossum_HTTP_Fields.List := null;
      Sink : access Stream'Class := null)
     with Post => Last <= Output'Length
       and then (if Status /= OK then Last = 0);
   procedure Request_IPv6
     (Host, Target : String; Address : IPv6; Port : Positive;
      TLS : Boolean; Verb : Method; Body_Data : String;
      Content_Type : String; Timeout_MS : Natural;
      Output : out String; Last : out Natural; HTTP_Status : out Natural;
      Status : out Result; Allow_Test_Loopback : Boolean := False;
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      Response_Headers : access Stabbypossum_HTTP_Fields.List := null;
      Sink : access Stream'Class := null)
     with Post => Last <= Output'Length
       and then (if Status /= OK then Last = 0);
   --  The same, to Address (Address_6 with Use_IPv6), the body in Answer:
   --  the buffer is grown as the body comes (64 KiB, then doubled), never
   --  past Capacity, where Request takes an Output of the whole Capacity
   --  before the first byte.  A body over Capacity is Response_Too_Large,
   --  as with Request.  Allocated is the size the buffer reached (0 when
   --  nothing came), for the tests.
   procedure Request_Growing
     (Host, Target : String; Use_IPv6 : Boolean;
      Address : IPv4; Address_6 : IPv6; Port : Positive;
      TLS : Boolean; Verb : Method; Body_Data : String;
      Content_Type : String; Timeout_MS : Natural; Capacity : Natural;
      Answer : out Ada.Strings.Unbounded.Unbounded_String;
      Last : out Natural; HTTP_Status : out Natural;
      Status : out Result; Allocated : out Natural;
      Allow_Test_Loopback : Boolean := False;
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      Response_Headers : access Stabbypossum_HTTP_Fields.List := null;
      Sink : access Stream'Class := null)
     with Post => Last <= Capacity and then Allocated <= Capacity
       and then (if Status /= OK then Last = 0);
private
   type Stream is new Ada.Finalization.Limited_Controlled with record
      Handle : aliased System.Address := System.Null_Address;
   end record;
   overriding procedure Finalize (Item : in out Stream);
end Native_HTTP_Client;
