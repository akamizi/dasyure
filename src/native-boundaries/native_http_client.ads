with Stabbypossum_IP_Safety_Helpers;
with Stabbypossum_HTTP_Fields;
with Ada.Finalization;
with Ada.Streams;
with System;

package Native_HTTP_Client is
   type Method is (Get, Head, Post);
   type Result is (OK, Invalid_Input, Forbidden_Address, Timed_Out,
                  TLS_Error, Transport_Error, Response_Too_Large, Internal_Error);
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
private
   type Stream is new Ada.Finalization.Limited_Controlled with record
      Handle : aliased System.Address := System.Null_Address;
   end record;
   overriding procedure Finalize (Item : in out Stream);
end Native_HTTP_Client;
