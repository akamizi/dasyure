with Ada.Strings.Unbounded;
with GNAT.Sockets;
with Native_HTTP_Client;
with Stabbypossum_HTTP_Fields;
package Native_HTTP_Fetch is
   type Outcome is record
      Status : Native_HTTP_Client.Result := Native_HTTP_Client.Invalid_Input;
      HTTP_Status : Natural := 0;
      Headers : Stabbypossum_HTTP_Fields.List;
      Body_Text : Ada.Strings.Unbounded.Unbounded_String;
      Actual_Length : Natural := 0;
   end record;
   -- URL/DNS/ownership boundary shared by application callers. A resolved
   -- numeric destination is pinned in curl; redirects never bypass this gate.
   function Fetch
     (URL : String; Verb : Native_HTTP_Client.Method;
      Headers : Stabbypossum_HTTP_Fields.List; Body_Data, Content_Type : String;
      Timeout_MS, Capacity : Natural; Allow_Test_Loopback : Boolean := False;
      Sink : access Native_HTTP_Client.Stream'Class := null)
      return Outcome;
   -- The same, to Peer, an address of the URL's host that the caller
   -- resolved and checked: the name is not resolved a second time.
   function Fetch_Resolved
     (URL : String; Peer : GNAT.Sockets.Inet_Addr_Type;
      Verb : Native_HTTP_Client.Method;
      Headers : Stabbypossum_HTTP_Fields.List; Body_Data, Content_Type : String;
      Timeout_MS, Capacity : Natural; Allow_Test_Loopback : Boolean := False;
      Sink : access Native_HTTP_Client.Stream'Class := null)
      return Outcome;
end Native_HTTP_Fetch;
