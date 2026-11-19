with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;
with Stabbypossum_URL_Helpers;
with Stabbypossum_HTTP_Out_Helpers;
with HTTP_Limits;
with Stabbypossum_Name_Resolver;
package body Native_HTTP_Fetch is
   --  With Pinned, Peer is the address, resolved by the caller; without,
   --  the name is resolved here.
   function Run
     (URL : String; Pinned : Boolean; Peer_Given : GNAT.Sockets.Inet_Addr_Type;
      Verb : Native_HTTP_Client.Method;
      Headers : Stabbypossum_HTTP_Fields.List; Body_Data, Content_Type : String;
      Timeout_MS, Capacity : Natural; Allow_Test_Loopback : Boolean := False;
      Sink : access Native_HTTP_Client.Stream'Class := null)
      return Outcome
   is
      use GNAT.Sockets;
      use Native_HTTP_Client;
      use Ada.Strings.Unbounded;
      type Buffer_Access is access String;
      procedure Free is new Ada.Unchecked_Deallocation (String, Buffer_Access);
      Buffer : Buffer_Access;
      Answer : Outcome;
      Response_Headers : aliased Stabbypossum_HTTP_Fields.List;
      Last : Natural := 0;
      Normalized_URL : constant String := URL;
   begin
      if Normalized_URL'Length > Stabbypossum_URL_Helpers.Max_URL_Length
        or else not Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (Normalized_URL)
      then return Answer; end if;
      declare
         Authority : constant String := Stabbypossum_URL_Helpers.Host_Part (Normalized_URL);
         Host : constant String := Stabbypossum_URL_Helpers.Strip_Port (Authority);
         Raw_Target : constant String := Stabbypossum_URL_Helpers.Target_Part (Normalized_URL);
         Target : constant String := (if Raw_Target = "" then "/" else "/" & Raw_Target);
         TLS : constant Boolean := Normalized_URL (1 .. 8) = "https://";
         Colon : constant Natural := Ada.Strings.Fixed.Index (Authority, ":");
         Port : constant Positive :=
           (if Colon = 0 then (if TLS then 443 else 80)
            else Positive'Value (Authority (Colon + 1 .. Authority'Last)));
      begin
         if not HTTP_Limits.Host_OK (Host) or else Port > 65_535
           or else not HTTP_Limits.Target_OK (Target)
         then return Answer; end if;
         Answer.Status := Transport_Error;
         declare
            Addresses : constant Stabbypossum_Name_Resolver.Answer :=
              (if Pinned
               then (Count => 1, Addresses => [1 => Peer_Given, others => <>],
                     Timed_Out => False)
               else Stabbypossum_Name_Resolver.Lookup (Host));
            Selected : Natural := 0;
         begin
            -- Prefer IPv4 like the former host lookup, using IPv6 for AAAA-only
            -- hosts. Never repeat a possibly transmitted POST on another peer.
            for I in 1 .. Addresses.Count loop
               if Addresses.Addresses (I).Family = Family_Inet then Selected := I; exit; end if;
               if Selected = 0 and then Addresses.Addresses (I).Family = Family_Inet6 then
                  Selected := I;
               end if;
            end loop;
            if Selected = 0 then return Answer; end if;
            Buffer := new String (1 .. Capacity);
            declare
               Peer : constant Inet_Addr_Type := Addresses.Addresses (Selected);
            begin
               if Peer.Family = Family_Inet then
                  Request (Host, Target,
                    [Natural (Peer.Sin_V4 (1)), Natural (Peer.Sin_V4 (2)),
                     Natural (Peer.Sin_V4 (3)), Natural (Peer.Sin_V4 (4))],
                    Port, TLS, Verb, Body_Data, Content_Type, Timeout_MS,
                    Buffer.all, Last, Answer.HTTP_Status, Answer.Status,
                    Allow_Test_Loopback, Headers, Response_Headers'Access, Sink);
               else
                  declare
                     IP : IPv6;
                  begin
                     for I in IP'Range loop IP (I) := Natural (Peer.Sin_V6 (I)); end loop;
                     Request_IPv6 (Host, Target, IP, Port, TLS, Verb, Body_Data,
                       Content_Type, Timeout_MS, Buffer.all, Last, Answer.HTTP_Status,
                       Answer.Status, Allow_Test_Loopback, Headers, Response_Headers'Access, Sink);
                  end;
               end if;
            end;
            if Answer.Status = OK then
               Answer.Body_Text := To_Unbounded_String (Buffer (1 .. Last));
               Answer.Headers := Response_Headers;
               Answer.Actual_Length := Last;
            elsif Answer.Status = Response_Too_Large then
               Answer.Actual_Length := (if Capacity < Natural'Last then Capacity + 1 else Capacity);
            end if;
            Free (Buffer);
         end;
      end;
      return Answer;
   exception
      when others =>
         Free (Buffer);
         return (Status => Native_HTTP_Client.Transport_Error, others => <>);
   end Run;

   function Fetch
     (URL : String; Verb : Native_HTTP_Client.Method;
      Headers : Stabbypossum_HTTP_Fields.List; Body_Data, Content_Type : String;
      Timeout_MS, Capacity : Natural; Allow_Test_Loopback : Boolean := False;
      Sink : access Native_HTTP_Client.Stream'Class := null)
      return Outcome
   is
      Unused : GNAT.Sockets.Inet_Addr_Type;
   begin
      return Run (URL, False, Unused, Verb, Headers, Body_Data, Content_Type,
                  Timeout_MS, Capacity, Allow_Test_Loopback, Sink);
   end Fetch;

   function Fetch_Resolved
     (URL : String; Peer : GNAT.Sockets.Inet_Addr_Type;
      Verb : Native_HTTP_Client.Method;
      Headers : Stabbypossum_HTTP_Fields.List; Body_Data, Content_Type : String;
      Timeout_MS, Capacity : Natural; Allow_Test_Loopback : Boolean := False;
      Sink : access Native_HTTP_Client.Stream'Class := null)
      return Outcome is
     (Run (URL, True, Peer, Verb, Headers, Body_Data, Content_Type,
           Timeout_MS, Capacity, Allow_Test_Loopback, Sink));
end Native_HTTP_Fetch;
