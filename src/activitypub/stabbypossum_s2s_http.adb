with Ada.Characters.Handling;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with Native_HTTP_Fetch;
with Stabbypossum_HTTP_Fields;
with Stabbypossum_Base64;

with Ada.Calendar;
with Ada.Real_Time;
with Ada.Calendar.Formatting;
with Ada.Environment_Variables;

with GNAT.SHA256;
with GNAT.Sockets;

with Interfaces.C;
with System;

with Stabbypossum_Dead_Instances;
with Stabbypossum_Fetch_Pool;
with Stabbypossum_FS;
with Stabbypossum_Webfinger;
with Stabbypossum_Actor;
with Stabbypossum_HTTP_In_Helpers;
with Stabbypossum_HTTP_Signature_Boundary;
with Stabbypossum_HTTP_Structured_Signatures;
with Stabbypossum_HTTP_Date_Format_Helpers;
with Stabbypossum_HTTP_Date_Helpers;
with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_HTTP_Signature_Helpers;
with Stabbypossum_IP_Safety_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Name_Resolver;
with Stabbypossum_OpenSSL_Handles;
with Stabbypossum_Outbound_Timing;
with Stabbypossum_Peer_Capabilities;
with Stabbypossum_Protocol_Health;
with Stabbypossum_Remote_Failure;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Remote_Emoji_Helpers;
with Stabbypossum_RSA_Verification;
with Stabbypossum_Signing_Keystore;
with Stabbypossum_String_Helpers;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_S2S_HTTP is

   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use Stabbypossum_JSON;

   --  FEP-8fcf: signed with the rest when a delivery carries it.
   Sync_Header : constant String := "collection-synchronization";
   use Stabbypossum_String_Helpers;
   use type Stabbypossum_JSON.Value_Kind;
   use type Interfaces.C.int;
   use type System.Address;
   use type Stabbypossum_HTTP_Signature_Helpers.Legacy_Algorithm;
   use type Stabbypossum_Inbound_Signature_Helpers.Actor_Key_Fetch_Result;
   use type
     Stabbypossum_Inbound_Signature_Helpers.Signature_Verification_Result;

   package C renames Interfaces.C;

   Delivery_Accept_Header : constant String :=
     "application/activity+json, application/ld+json, application/json, "
     & "text/html, text/plain";
   function EVP_DigestSignInit
     (Ctx : System.Address;
      PCtx : System.Address;
      Typ : System.Address;
      Engine : System.Address;
      PKey : System.Address) return C.int
   with Import, Convention => C, External_Name => "EVP_DigestSignInit";

   function EVP_DigestSignUpdate
     (Ctx : System.Address;
      Data : System.Address;
      Cnt : C.size_t) return C.int
   with Import, Convention => C, External_Name => "EVP_DigestSignUpdate";

   function EVP_DigestSignFinal
     (Ctx : System.Address;
      Sig : System.Address;
      Siglen : access C.size_t) return C.int
   with Import, Convention => C, External_Name => "EVP_DigestSignFinal";

   procedure URL_Parts
     (URL    : String;
      Host   : out Unbounded_String;
      Target : out Unbounded_String)
   is
   begin
      Host := To_Unbounded_String (Stabbypossum_URL_Helpers.Host_Part (URL));
      Target := To_Unbounded_String (Stabbypossum_URL_Helpers.Target_Part (URL));
   end URL_Parts;

   function Method_Lower (Method : String) return String is
   begin
      return Stabbypossum_URL_Helpers.Method_Lower (Method);
   end Method_Lower;

   function Sign_RSA_SHA256 (Private_Key, Data : String) return String is
      package SSL renames Stabbypossum_OpenSSL_Handles;
      Key_Buffer : aliased String := Private_Key & ASCII.NUL;
      Data_Buffer : aliased String := Data;
      Bio : SSL.BIO;
      Key : SSL.PKey;
      Ctx : SSL.MD_Ctx;
      Siglen : aliased C.size_t := 0;
   begin
      Bio.Handle := SSL.BIO_New_Mem_Buf
        (Key_Buffer'Address, C.int (Private_Key'Length));
      if Bio.Handle = System.Null_Address then
         raise Constraint_Error with "BIO_new_mem_buf failed";
      end if;

      Key.Handle := SSL.PEM_Read_Bio_Private_Key
        (Bio.Handle, System.Null_Address, System.Null_Address,
         System.Null_Address);
      if Key.Handle = System.Null_Address then
         raise Constraint_Error with "PEM_read_bio_PrivateKey failed";
      end if;

      Ctx.Handle := SSL.EVP_MD_CTX_New;
      if Ctx.Handle = System.Null_Address
        or else EVP_DigestSignInit
          (Ctx.Handle, System.Null_Address, SSL.EVP_SHA256,
           System.Null_Address, Key.Handle) <= 0
        or else EVP_DigestSignUpdate
          (Ctx.Handle, Data_Buffer'Address, C.size_t (Data'Length)) <= 0
        or else EVP_DigestSignFinal
          (Ctx.Handle, System.Null_Address, Siglen'Access) <= 0
      then
         raise Constraint_Error with "EVP_DigestSign init failed";
      end if;

      declare
         Sig : aliased String (1 .. Natural (Siglen));
      begin
         if EVP_DigestSignFinal
           (Ctx.Handle, Sig'Address, Siglen'Access) <= 0
         then
            raise Constraint_Error with "EVP_DigestSign final failed";
         end if;

         return Stabbypossum_Base64.Encode
           (Sig (Sig'First .. Sig'First + Natural (Siglen) - 1));
      end;
   end Sign_RSA_SHA256;

   function Verify_RSA_SHA256
     (Public_Key : String;
      Data       : String;
      Signature  : String) return Boolean
   is
   begin
      return Stabbypossum_RSA_Verification.Verify (Public_Key, Data, Signature);
   end Verify_RSA_SHA256;

   function Secret_Key
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User) return String
   is
      From_Wallet : constant String :=
        Stabbypossum_Signing_Keystore.Secret_Key (Config, To_String (User.UID));
   begin
      if From_Wallet /= "" then
         return From_Wallet;
      end if;

      -- Fallback for an account not migrated to the encrypted keystore
      -- yet (key.json still present until the next `stabbypossum upgrade`).
      declare
         Root : constant String := To_String (User.Basedir);
         Path : constant String :=
           Root & "/key.json";
         Data : constant String :=
           Stabbypossum_FS.Read_Text_File_Under (Root, Path);
         JSON : constant Stabbypossum_JSON.Value := Read (Data);
      begin
         return String'(Stabbypossum_JSON.Get (JSON, "secret"));
      end;
   exception
      when others =>
         return "";
   end Secret_Key;

   function Sign_Payload
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Method : String;
      URL    : String;
      Payload : String := "";
      Sync    : String := "") return Stabbypossum_JSON.Value
   is

      Host     : Unbounded_String;
      Target   : Unbounded_String;
      Date     : constant String := Stabbypossum_HTTP_Date_Helpers.HTTP_Date;
      Hash     : constant GNAT.SHA256.Binary_Message_Digest :=
        GNAT.SHA256.Digest (Payload);
      Digest   : constant String :=
        "SHA-256=" & Stabbypossum_Base64.Encode (Hash);
      Sign_Str : Unbounded_String;
      Sig_B64  : Unbounded_String;
      Result   : Stabbypossum_JSON.Value := Create_Object;
      User_Agent : constant String :=
        Stabbypossum_Version.Runtime_Product_Token
        & "; +"
        & To_String (Config.Baseurl)
        & "/";
   begin
      URL_Parts (URL, Host, Target);
      Sign_Str := To_Unbounded_String
        (Stabbypossum_HTTP_Signature_Helpers.Signing_String
           (Lowercase_Method => Method_Lower (Method),
            Request_Target   => "/" & To_String (Target),
            Host             => To_String (Host),
            Digest           => Digest,
            HTTP_Date        => Date));
      if Sync /= "" then
         Append (Sign_Str, ASCII.LF & Sync_Header & ": " & Sync);
      end if;

      Sig_B64 := To_Unbounded_String
        (Sign_RSA_SHA256 (Secret_Key (Config, User), To_String (Sign_Str)));

      Stabbypossum_JSON.Set_Field (Result, "date", Date);
      Stabbypossum_JSON.Set_Field (Result, "digest", Digest);
      Stabbypossum_JSON.Set_Field (Result, "host", To_String (Host));
      Stabbypossum_JSON.Set_Field (Result, "user-agent", User_Agent);
      if Sync = "" then
         Stabbypossum_JSON.Set_Field (Result, "signature",
            Stabbypossum_HTTP_Signature_Helpers.Signature_Header_Value
              (Key_ID    => To_String (User.Actor) & "#main-key",
               Signature => To_String (Sig_B64)));
      else
         Stabbypossum_JSON.Set_Field (Result, Sync_Header, Sync);
         Stabbypossum_JSON.Set_Field (Result, "signature",
            "keyId=""" & To_String (User.Actor) & "#main-key"","
            & "algorithm=""rsa-sha256"","
            & "headers="""
            & Stabbypossum_HTTP_Signature_Helpers.Signed_Headers
            & " " & Sync_Header & ""","
            & "signature=""" & To_String (Sig_B64) & """");
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.sign_payload",
         Event   => "signed",
         Reason  => "outbound-payload-signed",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 358,
         Site    => "xulf-c27e589f-f98d-438c-82e8-e2066c7f080b",
         Extra   =>
           Stabbypossum_Log.Field ("method", Method)
           & Stabbypossum_Log.Field
             ("request-target",
              Method_Lower (Method) & " /" & To_String (Target))
           & Stabbypossum_Log.Field ("host", To_String (Host))
           & Stabbypossum_Log.Field ("date", Date)
           & Stabbypossum_Log.Field ("digest", Digest)
           & Stabbypossum_Log.Field
             ("signature-headers",
              Stabbypossum_HTTP_Signature_Helpers.Signed_Headers)
           & Stabbypossum_Log.Field
             ("signature-keyid", To_String (User.Actor) & "#main-key")
           & Stabbypossum_Log.Field ("payload-bytes", Payload'Length)
           & Stabbypossum_Log.Field ("signature-bytes", Length (Sig_B64))
           & Stabbypossum_Log.Field ("private-key-sent", "false"),
         Required_Fields =>
           "method,request-target,host,date,digest,signature-headers,"
           & "signature-keyid,payload-bytes,signature-bytes,"
           & "private-key-sent");

      if Method = "POST" then
         Result := Stabbypossum_JSON.With_Field (Result, "content-type", Stabbypossum_JSON.Create
           ("application/activity+json"));
      else
         Result := Stabbypossum_JSON.With_Field (Result, "accept", Stabbypossum_JSON.Create
           ("application/activity+json"));
      end if;

      return Result;
   end Sign_Payload;

   function To_Header_List
     (JSON : Stabbypossum_JSON.Value) return Stabbypossum_HTTP_Fields.List
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;

      procedure Add (Name : String; Value : Stabbypossum_JSON.Value) is
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
            Stabbypossum_HTTP_Fields.Add (Headers, Name, String'(Stabbypossum_JSON.Get (Value)));
         end if;
      end Add;
   begin
      Stabbypossum_JSON.Iterate (JSON, Add'Access);
      return Headers;
   end To_Header_List;


   function Empty_HTTP_Result (Status : Integer := 0) return HTTP_Result is
   begin
      return
        (Status => Status,
         Content_Type => Null_Unbounded_String,
         Link => Null_Unbounded_String,
         Etag => Null_Unbounded_String,
         Last_Modified => Null_Unbounded_String,
         Payload => Null_Unbounded_String);
   end Empty_HTTP_Result;

   -- SSRF guard: resolves Host (already stripped of any port) via the
   -- system resolver and rejects unless every returned address is
   -- ordinary public unicast space per Stabbypossum_IP_Safety_Helpers. A
   -- resolution failure, or a host that resolves to zero addresses, is
   -- treated as unsafe -- the caller either gets confirmation the target
   -- is a public address, or a controlled rejection, never a guess.
   function Loopback_Outbound_Allowed return Boolean is
      Var : constant String := "STABBYPOSSUM_ALLOW_LOOPBACK_OUTBOUND";
   begin
      return Ada.Environment_Variables.Exists (Var)
        and then Ada.Environment_Variables.Value (Var) = "1";
   end Loopback_Outbound_Allowed;

   -- Single per-address predicate shared by the pre-connect DNS check
   -- (Outbound_Host_Verdict, below) and the post-connect check
   -- (Connected_Peer_Is_Public, further down) that is the actual authority
   -- for whether a request is ever sent -- see the large comment above
   -- Guarded_HTTP_Fetch for why the pre-connect check alone cannot be
   -- trusted.
   function Address_Is_Public
     (Addr           : GNAT.Sockets.Inet_Addr_Type;
      Allow_Loopback : Boolean) return Boolean
   is
      use GNAT.Sockets;
   begin
      case Addr.Family is
         when Family_Inet =>
            return not
              (Stabbypossum_IP_Safety_Helpers.Is_Blocked_IPv4
                 (Natural (Addr.Sin_V4 (1)),
                  Natural (Addr.Sin_V4 (2)),
                  Natural (Addr.Sin_V4 (3)),
                  Natural (Addr.Sin_V4 (4)))
               and then not
                 (Allow_Loopback
                  and then Stabbypossum_IP_Safety_Helpers.Is_Loopback_IPv4
                    (Natural (Addr.Sin_V4 (1)))));
         when Family_Inet6 =>
            declare
               Octets : Stabbypossum_IP_Safety_Helpers.IPv6_Octets;
            begin
               for I in 1 .. 16 loop
                  Octets (I) := Natural (Addr.Sin_V6 (I));
               end loop;

               return not
                 (Stabbypossum_IP_Safety_Helpers.Is_Blocked_IPv6 (Octets)
                  and then not
                    (Allow_Loopback
                     and then Stabbypossum_IP_Safety_Helpers.Is_Loopback_IPv6
                       (Octets)));
            end;
      end case;
   end Address_Is_Public;

   --  The pre-check resolves the same few hosts over and over (every
   --  delivery to a peer), and glibc reads /etc/hosts byte by byte each
   --  time: a public verdict is remembered briefly.  Only positive verdicts
   --  are cached, so a transient resolver failure never sticks, and the
   --  address actually connected to is still validated by the fetch.
   Public_Verdict_TTL : constant Duration := 60.0;
   Public_Verdict_Slots : constant := 128;
   type Public_Verdict is record
      Host    : Ada.Strings.Unbounded.Unbounded_String;
      Expires : Ada.Calendar.Time;
   end record;
   type Public_Verdicts is array (1 .. Public_Verdict_Slots) of Public_Verdict;

   protected Public_Verdict_Cache is
      function Known (Host : String) return Boolean;
      procedure Remember (Host : String);
   private
      Slots : Public_Verdicts;
      Next  : Positive := 1;
   end Public_Verdict_Cache;

   protected body Public_Verdict_Cache is
      function Known (Host : String) return Boolean is
         Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      begin
         for Slot of Slots loop
            if Ada.Strings.Unbounded.To_String (Slot.Host) = Host
              and then Slot.Expires > Now
            then
               return True;
            end if;
         end loop;
         return False;
      end Known;

      procedure Remember (Host : String) is
      begin
         Slots (Next) :=
           (Host    => Ada.Strings.Unbounded.To_Unbounded_String (Host),
            Expires => Ada.Calendar.Clock + Public_Verdict_TTL);
         Next := (if Next = Public_Verdict_Slots then 1 else Next + 1);
      end Remember;
   end Public_Verdict_Cache;

   --  A host that timed out a moment ago would time out again: for a
   --  minute every request to it fails at once, as that timeout did,
   --  instead of waiting it out once more.  One fetch can ask the same
   --  host many times over -- a key, an actor, its collections, a chain
   --  of replies -- and a dead host cost a timeout each.  Only a timeout
   --  is kept, not a refusal, which is quick; any answer clears the host.
   --  Memory only, and no sanction: the dead-instance register is apart.
   Recent_Timeout_TTL : constant Duration := 60.0;
   Recent_Timeout_Slots : constant := 128;
   type Recent_Timeout is record
      Host    : Ada.Strings.Unbounded.Unbounded_String;
      Expires : Ada.Calendar.Time;
   end record;
   type Recent_Timeout_Array is array (1 .. Recent_Timeout_Slots) of Recent_Timeout;

   --  Whether the CA bundle that could not be loaded once has been
   --  logged: once is enough, every request after it reads it again.
   CA_Failure_Logged : Boolean := False with Atomic;

   protected Recent_Timeouts is
      function Holding (Host : String) return Boolean;
      procedure Note (Host : String);
      procedure Forget (Host : String);
   private
      Slots : Recent_Timeout_Array;
      Next  : Positive := 1;
   end Recent_Timeouts;

   protected body Recent_Timeouts is
      function Holding (Host : String) return Boolean is
         Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      begin
         if Host = "" then
            return False;
         end if;
         for Slot of Slots loop
            if Ada.Strings.Unbounded.To_String (Slot.Host) = Host
              and then Slot.Expires > Now
            then
               return True;
            end if;
         end loop;
         return False;
      end Holding;

      procedure Note (Host : String) is
      begin
         if Host = "" then
            return;
         end if;
         for Slot of Slots loop
            if Ada.Strings.Unbounded.To_String (Slot.Host) = Host then
               Slot.Expires := Ada.Calendar.Clock + Recent_Timeout_TTL;
               return;
            end if;
         end loop;
         Slots (Next) :=
           (Host    => Ada.Strings.Unbounded.To_Unbounded_String (Host),
            Expires => Ada.Calendar.Clock + Recent_Timeout_TTL);
         Next := (if Next = Recent_Timeout_Slots then 1 else Next + 1);
      end Note;

      procedure Forget (Host : String) is
      begin
         for Slot of Slots loop
            if Ada.Strings.Unbounded.To_String (Slot.Host) = Host then
               Slot.Host := Ada.Strings.Unbounded.Null_Unbounded_String;
            end if;
         end loop;
      end Forget;
   end Recent_Timeouts;

   --  A name that does not resolve is not a dangerous name.  Both used
   --  to answer False and be logged as "unsafe-outbound-url", retry
   --  false: on 2026-10-01 a DNS server that refused every query made
   --  mastodon.uno look like an address on our own network, and what
   --  depended on reaching it was given up for lost.
   type Host_Verdict is (Host_Public, Host_Not_Public, Host_Unresolved);

   --  One lookup, with the resolver's deadline, its time added to the
   --  task's.  The verdict is on the IPv4 addresses, as when it came from
   --  gethostbyname(3): every one must be public, and Peer is the first,
   --  the address a request goes to.  A name with no IPv4 address, or
   --  none within the deadline (Timed_Out), is unresolved.
   procedure Resolve_Outbound_Host
     (Host      : String;
      Verdict   : out Host_Verdict;
      Peer      : out GNAT.Sockets.Inet_Addr_Type;
      Timed_Out : out Boolean)
   is
      use GNAT.Sockets;
      use type Ada.Real_Time.Time;
      Allow_Loopback : constant Boolean := Loopback_Outbound_Allowed;
      Started : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Found   : constant Stabbypossum_Name_Resolver.Answer :=
        Stabbypossum_Name_Resolver.Lookup
          (Stabbypossum_URL_Helpers.Strip_Port (Host));
      Have_IPv4 : Boolean := False;
   begin
      Stabbypossum_Outbound_Timing.Add_Resolve
        (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Started));
      Timed_Out := Found.Timed_Out;
      Verdict := Host_Public;
      for N in 1 .. Found.Count loop
         if Found.Addresses (N).Family = Family_Inet then
            if not Have_IPv4 then
               Peer := Found.Addresses (N);
               Have_IPv4 := True;
            end if;
            if not Address_Is_Public (Found.Addresses (N), Allow_Loopback) then
               Verdict := Host_Not_Public;
            end if;
         end if;
      end loop;
      if not Have_IPv4 then
         Verdict := Host_Unresolved;
      end if;
   end Resolve_Outbound_Host;

   function Outbound_Host_Verdict (Host : String) return Host_Verdict is
      Bare_Host : constant String :=
        Stabbypossum_URL_Helpers.Strip_Port (Host);
      Verdict   : Host_Verdict;
      Peer      : GNAT.Sockets.Inet_Addr_Type;
      Timed_Out : Boolean;
   begin
      if Public_Verdict_Cache.Known (Bare_Host) then
         return Host_Public;
      end if;
      Resolve_Outbound_Host (Bare_Host, Verdict, Peer, Timed_Out);
      if Verdict = Host_Public then
         Public_Verdict_Cache.Remember (Bare_Host);
      end if;
      return Verdict;
   end Outbound_Host_Verdict;

   -- A request resolves its host once (Check_Outbound_URL with Pin, from
   -- Guarded_Raw_Fetch), with the resolver's deadline.  The address it
   -- checked is the one pinned in libcurl (CURLOPT_RESOLVE), which never
   -- resolves on its own, and Native_HTTP_Client checks that address
   -- again before it connects: with no second lookup, a name that changes
   -- its answer (DNS rebinding) cannot send the request elsewhere.  The
   -- other callers of Outbound_URL_Allowed only check, before work.
   --  The traffic the register of dead instances counts and holds back:
   --  deliveries, actor and object fetches, webfinger.  Feeds, webhooks,
   --  previews and emoji are not ActivityPub peers.
   function Is_ActivityPub_Operation (Operation : String) return Boolean is
     (Operation in "webfinger" | "unsigned-get"
      or else (Operation'Length > 7
               and then Operation
                 (Operation'First .. Operation'First + 6) = "signed-"));

   --  A dead instance is not asked: no name lookup, no connection.  One
   --  line a day says so, however much was meant for it.
   function Dead_Host_Held_Back
     (URL       : String;
      Operation : String) return Boolean
   is
   begin
      if not Is_ActivityPub_Operation (Operation)
        or else Stabbypossum_Dead_Instances.Bypassed
        or else not Stabbypossum_Dead_Instances.Is_Dead (URL)
      then
         return False;
      end if;
      Stabbypossum_Remote_Failure.Note_Not_Contacted;
      if Stabbypossum_Dead_Instances.Should_Log_Drop (URL) then
         Stabbypossum_Log.Warn_XULF
           (Context => "s2s.http",
            Event   => "dead-instance",
            Reason  => "not-contacted",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1,
            Site    => "xulf-9a4c2e71-5b08-4d3f-8e16-7c2b9f0a4d58",
            Extra   =>
              Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field
                ("host", Stabbypossum_Dead_Instances.Host_Of (URL))
              & Stabbypossum_Log.Field ("once-per", "day")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "operation,host,once-per,retry");
      end if;
      return True;
   end Dead_Host_Held_Back;

   --  With Pin, the name is resolved here whatever the cache says, and
   --  Peer is the checked address the request is to go to: one lookup
   --  per request.  Without, a public verdict of the last minute does.
   procedure Check_Outbound_URL
     (URL       : String;
      Operation : String;
      Pin       : Boolean;
      Allowed   : out Boolean;
      Peer      : out GNAT.Sockets.Inet_Addr_Type)
   is
      Held_Back : constant Boolean := Dead_Host_Held_Back (URL, Operation);
      Host : constant String :=
        (if Held_Back then ""
         else Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
      Verdict   : Host_Verdict := Host_Not_Public;
      Timed_Out : Boolean := False;
   begin
      Allowed := False;
      if not Held_Back
        and then Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (URL)
        and then Host /= ""
      then
         if Pin then
            Resolve_Outbound_Host (Host, Verdict, Peer, Timed_Out);
         else
            Verdict := Outbound_Host_Verdict (Host);
         end if;
      end if;
      if Held_Back then
         return;
      elsif Verdict = Host_Public then
         Allowed := True;
         return;
      elsif Verdict = Host_Unresolved then
         --  The remote is unreachable for now, not refused: whatever
         --  needed it is tried again.
         Stabbypossum_Remote_Failure.Note ("dns-unresolved", Host);
         if Is_ActivityPub_Operation (Operation) then
            Stabbypossum_Dead_Instances.Record_Failure (URL, "dns-unresolved");
         end if;
         Stabbypossum_Log.Warn_XULF
           (Context => "s2s.http",
            Event   => "url-unreachable",
            Reason  => "dns-unresolved",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field ("host", Host)
              & Stabbypossum_Log.Field
                ("lookup", (if Timed_Out then "timed-out" else "no-address"))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "operation,url,host,lookup,retry");
         return;
      end if;

      if not Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (URL)
        or else Host = ""
      then
         --  A URL a peer gave us that is not one to follow (a `//` in
         --  its path, an at:// id, an encoded dot or slash): the peer's
         --  doing, refused, nothing of ours failed.
         Stabbypossum_Log.Warn_XULF
           (Context => "s2s.http",
            Event   => "url-rejected",
            Reason  =>
              (if Stabbypossum_HTTP_Out_Helpers.Has_Dangerous_Percent_Encoding
                    (URL)
               then "url-has-encoded-dot-slash-or-backslash"
               else "unsafe-outbound-url"),
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 603,
            Extra   =>
              Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field ("retry", "false"));
      else
         Stabbypossum_Log.Error_XULF
           (Context => "s2s.http",
            Event   => "url-rejected",
            Reason  => "host-not-public",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 603,
            Extra   =>
              Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field ("host", Host)
              & Stabbypossum_Log.Field ("retry", "false"));
      end if;
   end Check_Outbound_URL;

   function Outbound_URL_Allowed
     (URL       : String;
      Operation : String) return Boolean
   is
      Allowed : Boolean;
      Unused  : GNAT.Sockets.Inet_Addr_Type;
   begin
      Check_Outbound_URL (URL, Operation, False, Allowed, Unused);
      return Allowed;
   end Outbound_URL_Allowed;
   -- The native boundary pins a validated numeric destination in libcurl,
   -- preserving the original Host/SNI and forbidding hidden redirects/proxies.
   -- Response storage is bounded by the caller's existing payload size class.

   type Guarded_Fetch_Outcome is record
      Result         : HTTP_Result;
      Raw_Status     : Integer;
      Response_Bytes : Natural;
      Rebind_Blocked : Boolean;
   end record;

   type Guarded_Raw_Outcome is record
      Rebind_Blocked : Boolean := False;
      Fetched        : Boolean := False;
      Raw_Status     : Integer := 0;
      Content_Type   : Unbounded_String := Null_Unbounded_String;
      Link           : Unbounded_String := Null_Unbounded_String;
      Etag           : Unbounded_String := Null_Unbounded_String;
      Last_Modified  : Unbounded_String := Null_Unbounded_String;
      Body_Text      : Unbounded_String := Null_Unbounded_String;
      Actual_Length  : Natural := 0;
   end record;

   -- Does the actual connect+validate+send+bounded-read work described in
   -- the comment above; returns the raw response with no trust decision
   -- applied yet. Guarded_HTTP_Fetch (below) layers Is_Trusted_Response and
   -- HTTP_Result construction on top for its callers;
   -- Plain_Get_Remote_Emoji calls this directly and applies its own
   -- Check_Remote_Emoji policy instead, since image responses do not fit
   -- Stabbypossum_HTTP_Out_Helpers.Response_Kind.
   function Guarded_Raw_Fetch
     (Method       : String;
      URL          : String;
      Operation    : String;
      Cap          : Natural;
      Headers      : Stabbypossum_HTTP_Fields.List;
      Timeouts     : Duration;
      Payload      : String := "";
      Content_Type : String := "") return Guarded_Raw_Outcome
   is
      package Fields renames Stabbypossum_HTTP_Fields;
      use type Native_HTTP_Client.Result;
      Seconds : constant Duration := Timeouts;
      Milliseconds : constant Natural :=
        (if Seconds <= 0.0 or else Seconds >= Duration (Natural'Last / 1_000)
         then 0 else Natural (Seconds * 1_000));
      Counted : constant Boolean := Is_ActivityPub_Operation (Operation);
      Allowed : Boolean;
      Peer    : GNAT.Sockets.Inet_Addr_Type;
   begin
      Check_Outbound_URL (URL, Operation, True, Allowed, Peer);
      if not Allowed then return (others => <>); end if;
      if Recent_Timeouts.Holding (Stabbypossum_URL_Helpers.Hostname_From_URL (URL)) then
         Stabbypossum_Remote_Failure.Note
           ("timeout", Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.http", Event => "held-back",
            Reason => "timed-out-a-moment-ago",
            Site => "xulf-9b3e6c21-4d7a-4f85-b0e2-7a1c5d8f3e64",
            File => "src/activitypub/stabbypossum_s2s_http.adb", Line => 1,
            Extra => Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field ("retry", "true"));
         return (Fetched => True, Raw_Status => 408,
                 Content_Type => To_Unbounded_String ("text/plain"),
                 Body_Text => To_Unbounded_String (Method & " Timeout"),
                 Actual_Length => Method'Length + 8, others => <>);
      end if;
      declare
         use type Ada.Real_Time.Time;
         Started : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
         Raw : constant Native_HTTP_Fetch.Outcome := Native_HTTP_Fetch.Fetch_Resolved
           (URL, Peer,
            (if Method = "POST" then Native_HTTP_Client.Post
             elsif Method = "HEAD" then Native_HTTP_Client.Head
             else Native_HTTP_Client.Get),
            Headers, Payload, Content_Type, Milliseconds, Cap,
            Allow_Test_Loopback => Loopback_Outbound_Allowed);
      begin
         Stabbypossum_Outbound_Timing.Add_HTTP
           (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Started));
         if Native_HTTP_Client.CA_Store_State = 2
           and then not CA_Failure_Logged
         then
            CA_Failure_Logged := True;
            Stabbypossum_Log.Error_XULF
              (Context => "s2s.http", Event => "ca-store-not-loaded",
               Reason => "ca-bundle-unreadable",
               File => "src/activitypub/stabbypossum_s2s_http.adb", Line => 1,
               Site => "xulf-3c7e1a59-8d2f-4b64-a0e9-6f5b2d8c1e47",
               Extra => Stabbypossum_Log.Field
                          ("bundle", "/etc/ssl/certs/ca-certificates.crt")
                 & Stabbypossum_Log.Field ("effect", "read-per-request")
                 & Stabbypossum_Log.Field ("retry", "false"));
         end if;
         if Raw.Status = Native_HTTP_Client.Forbidden_Address then
            Stabbypossum_Log.Error_XULF
              (Context => "s2s.http", Event => "url-rejected",
               Reason => "dns-rebind-blocked",
               File => "src/activitypub/stabbypossum_s2s_http.adb", Line => 1,
               Extra => Stabbypossum_Log.Field ("operation", Operation)
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field ("retry", "false"));
            return (Rebind_Blocked => True, others => <>);
         elsif Raw.Status = Native_HTTP_Client.Timed_Out then
            Recent_Timeouts.Note (Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
            Stabbypossum_Remote_Failure.Note
              ("timeout", Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
            if Counted then
               Stabbypossum_Dead_Instances.Record_Failure (URL, "timeout");
            end if;
            return (Fetched => True, Raw_Status => 408,
                    Content_Type => To_Unbounded_String ("text/plain"),
                    Body_Text => To_Unbounded_String (Method & " Timeout"),
                    Actual_Length => Method'Length + 8, others => <>);
         elsif Raw.Status = Native_HTTP_Client.Response_Too_Large then
            -- Preserve the existing oversized-response rejection in the caller.
            return (Fetched => True, Actual_Length => Raw.Actual_Length, others => <>);
         elsif Raw.Status /= Native_HTTP_Client.OK then
            if Raw.Status in Native_HTTP_Client.TLS_Error
                           | Native_HTTP_Client.Transport_Error
            then
               Stabbypossum_Remote_Failure.Note
                 ((if Raw.Status = Native_HTTP_Client.TLS_Error
                   then "tls-error" else "connection-failed"),
                  Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
               if Counted then
                  Stabbypossum_Dead_Instances.Record_Failure
                    (URL,
                     (if Raw.Status = Native_HTTP_Client.TLS_Error
                      then "tls-error" else "connection-failed"));
               end if;
            end if;
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.http", Event => "fetch-failed",
               Reason => "native-fetch-failed",
               Site => "xulf-3a62eb4b-261d-420d-b803-48f90ce0ea12",
               File => "src/activitypub/stabbypossum_s2s_http.adb", Line => 1,
               Extra => Stabbypossum_Log.Field ("operation", Operation)
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field ("result", Native_HTTP_Client.Result'Image (Raw.Status))
                 & Stabbypossum_Log.Field ("retry", "true"));
            return (others => <>);
         end if;
         if Stabbypossum_Remote_Failure.Transient_Status (Raw.HTTP_Status) then
            Stabbypossum_Remote_Failure.Note
              ("http-" & Ada.Strings.Fixed.Trim (Natural'Image (Raw.HTTP_Status), Ada.Strings.Left),
               Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
            if Counted then
               Stabbypossum_Dead_Instances.Record_Failure
                 (URL,
                  "http-" & Ada.Strings.Fixed.Trim
                    (Natural'Image (Raw.HTTP_Status), Ada.Strings.Left));
            end if;
         elsif Counted then
            --  Any other answer, a refusal included, is a machine that
            --  is there.
            Stabbypossum_Dead_Instances.Record_Answer (URL);
         end if;
         Recent_Timeouts.Forget (Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
         return
           (Rebind_Blocked => False, Fetched => True,
            Raw_Status => Raw.HTTP_Status,
            Content_Type => To_Unbounded_String (Fields.Get_Values (Raw.Headers, "content-type")),
            Link => To_Unbounded_String (Fields.Get_Values (Raw.Headers, "link")),
            Etag => To_Unbounded_String (Fields.Get_Values (Raw.Headers, "etag")),
            Last_Modified => To_Unbounded_String (Fields.Get_Values (Raw.Headers, "last-modified")),
            Body_Text => Raw.Body_Text, Actual_Length => Raw.Actual_Length);
      end;
   exception
      when Error : others =>
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.http", Event => "fetch-failed",
            Reason => "guarded-fetch-exception",
            Site => "xulf-6b6d3a2f-9c1e-4f7a-8d3b-2a5c9e7f1b4d",
            File => "src/activitypub/stabbypossum_s2s_http.adb", Line => 1,
            Extra => Stabbypossum_Log.Field ("operation", Operation)
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field ("error", Ada.Exceptions.Exception_Information (Error))
              & Stabbypossum_Log.Field ("retry", "true"));
         return (others => <>);
   end Guarded_Raw_Fetch;

   function Guarded_HTTP_Fetch
     (Method       : String;
      URL          : String;
      Operation    : String;
      Kind         : Stabbypossum_HTTP_Out_Helpers.Response_Kind;
      Headers      : Stabbypossum_HTTP_Fields.List;
      Timeouts     : Duration;
      Payload      : String := "";
      Content_Type : String := "";
      Optional     : Boolean := False) return Guarded_Fetch_Outcome
   is
      Raw : constant Guarded_Raw_Outcome :=
        Guarded_Raw_Fetch
          (Method, URL, Operation,
           Stabbypossum_HTTP_Out_Helpers.Max_Body_Length (Kind),
           Headers, Timeouts, Payload, Content_Type);
   begin
      if not Raw.Fetched then
         return
           (Result => Empty_HTTP_Result,
            Raw_Status => 0,
            Response_Bytes => 0,
            Rebind_Blocked => Raw.Rebind_Blocked);
      end if;

      declare
         Status : constant Integer :=
           (if Raw.Raw_Status = 408
              and then
                (To_String (Raw.Body_Text) = Operation & " Timeout"
                 or else To_String (Raw.Body_Text) = Method & " Timeout")
            then 599
            else Raw.Raw_Status);
         Response_Content_Type : constant String := To_String (Raw.Content_Type);
         Link : constant String := To_String (Raw.Link);
         Etag : constant String := To_String (Raw.Etag);
         Last_Modified : constant String := To_String (Raw.Last_Modified);
         Payload_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Trusted_Response
             (Status, Response_Content_Type, Raw.Actual_Length, Kind);
         Link_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Safe_Header_Value (Link);
         Etag_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Safe_Header_Value
             (Etag, Limit => 1024);
         Last_Modified_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Safe_Header_Value
             (Last_Modified, Limit => 1024);
      begin
         --  A remote that answers with what we will not take is the
         --  remote's fault; refusing it is the guard working.  For a
         --  request we can do without, a count for instance, it is not
         --  worth a warning: whoever needs to know is told by the protocol
         --  check of the requests that are not optional.
         if not Payload_OK and then Optional then
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.http",
               Event   => "response-rejected",
               Reason  => "untrusted-response-payload",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 561,
               Site    => "xulf-b4ca242f-aa17-4734-86ec-c4f0567df638",
               Extra   =>
                 Stabbypossum_Log.Field ("operation", Operation)
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field ("optional", "true")
                 & Stabbypossum_Log.Field ("retry", "false"));
         elsif not Payload_OK then
            Stabbypossum_Log.Warn_XULF
              (Context => "s2s.http",
               Event   => "response-rejected",
               Reason  => "untrusted-response-payload",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 562,
               Extra   =>
                 Stabbypossum_Log.Field ("operation", Operation)
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field
                   ("status",
                    Ada.Strings.Fixed.Trim
                      (Integer'Image (Status), Ada.Strings.Left))
                 & Stabbypossum_Log.Field
                   ("content-type", Response_Content_Type)
                 & Stabbypossum_Log.Field ("payload-bytes", Raw.Actual_Length)
                 & Stabbypossum_Log.Field ("retry", "false"));
         end if;

         if not Link_OK or else not Etag_OK or else not Last_Modified_OK then
            Stabbypossum_Log.Warn_XULF
              (Context => "s2s.http",
               Event   => "header-rejected",
               Reason  => "unsafe-response-header",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 578,
               Extra   =>
                 Stabbypossum_Log.Field ("operation", Operation)
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field ("link-ok", Boolean'Image (Link_OK))
                 & Stabbypossum_Log.Field ("etag-ok", Boolean'Image (Etag_OK))
                 & Stabbypossum_Log.Field
                   ("last-modified-ok",
                    Boolean'Image (Last_Modified_OK))
                 & Stabbypossum_Log.Field ("retry", "false"));
         end if;

         return
           (Result =>
              (Status => Status,
               Content_Type => To_Unbounded_String (Response_Content_Type),
               Link => To_Unbounded_String (if Link_OK then Link else ""),
               Etag => To_Unbounded_String (if Etag_OK then Etag else ""),
               Last_Modified =>
                 To_Unbounded_String
                   (if Last_Modified_OK then Last_Modified else ""),
               Payload =>
                 (if Payload_OK then Raw.Body_Text
                  else Null_Unbounded_String)),
            Raw_Status => Raw.Raw_Status,
            Response_Bytes => Raw.Actual_Length,
            Rebind_Blocked => False);
      end;
   end Guarded_HTTP_Fetch;

   function Signed_Request
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Method  : String;
      URL     : String;
      Payload : String := "";
      Timeout : Duration := 0.0;
      Accept_Header : String := "application/activity+json";
      RFC9421 : Boolean := False;
      Sync    : String := "";
      Optional : Boolean := False) return HTTP_Result
   is
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
      Response_Kind : constant Stabbypossum_HTTP_Out_Helpers.Response_Kind :=
        (if Method = "POST" then Stabbypossum_HTTP_Out_Helpers.Delivery_Response
         elsif Stabbypossum_HTTP_In_Helpers.Is_Activity_JSON_Accept_Header
           (Accept_Header)
         then Stabbypossum_HTTP_Out_Helpers.Activity_JSON_Response
         else Stabbypossum_HTTP_Out_Helpers.Generic_JSON_Response);
      Outcome : Guarded_Fetch_Outcome;
   begin
      --  The guarded fetch checks the URL, with the one lookup the
      --  request makes; a check here as well resolved the name twice.
      declare
         Headers : Stabbypossum_JSON.Value :=
           (if RFC9421
            then Sign_Payload_RFC9421 (Config, User, Method, URL, Payload, Sync)
            else Sign_Payload (Config, User, Method, URL, Payload, Sync));
         H_List : Stabbypossum_HTTP_Fields.List;
         Host : Unbounded_String;
         Target : Unbounded_String;
      begin
         if Method = "POST" then
            Stabbypossum_JSON.Set_Field (Headers, "accept", Delivery_Accept_Header);
         else
            Stabbypossum_JSON.Set_Field (Headers, "accept", Accept_Header);
         end if;

         H_List := To_Header_List (Headers);

         if Method = "POST" then
            URL_Parts (URL, Host, Target);
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.signed_request",
               Event   => "request",
               Reason  => "signed-http-request-debug",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 667,
               Site    => "xulf-24c7a195-b546-4dd5-b088-d8cb1ab2fd6e",
               Extra   =>
                 Stabbypossum_Log.Field ("method", Method)
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field
                   ("request-target",
                    Method_Lower (Method) & " /" & To_String (Target))
                 & Stabbypossum_Log.Field ("host", String_Field (Headers, "host"))
                 & Stabbypossum_Log.Field ("date", String_Field (Headers, "date"))
                 & Stabbypossum_Log.Field
                   ("digest", String_Field (Headers, "digest"))
                 & Stabbypossum_Log.Field
                   ("content-type", String_Field (Headers, "content-type"))
                 & Stabbypossum_Log.Field
                   ("accept", String_Field (Headers, "accept"))
                 & Stabbypossum_Log.Field
                   ("user-agent", String_Field (Headers, "user-agent"))
                 & Stabbypossum_Log.Field
                   ("signature-bytes",
                    String_Field (Headers, "signature")'Length)
                 & Stabbypossum_Log.Field
                   ("signature-headers",
                    Stabbypossum_HTTP_Signature_Helpers.Signed_Headers)
                 & Stabbypossum_Log.Field
                   ("signature-keyid", To_String (User.Actor) & "#main-key")
                 & Stabbypossum_Log.Field ("private-key-sent", "false")
                 & Stabbypossum_Log.Field ("payload-bytes", Payload'Length),
               Required_Fields =>
                 "method,url,request-target,host,date,digest,content-type,"
                 & "accept,user-agent,signature-bytes,signature-headers,"
                 & "signature-keyid,"
                 & "private-key-sent,payload-bytes");

            Outcome := Guarded_HTTP_Fetch
              (Method       => "POST",
               URL          => URL,
               Operation    => "signed-" & Method,
               Kind         => Response_Kind,
               Headers      => H_List,
               Timeouts     => T,
               Payload      => Payload,
               Content_Type => "application/activity+json",
               Optional     => Optional);
         else
            Outcome := Guarded_HTTP_Fetch
              (Method    => "GET",
               URL       => URL,
               Operation => "signed-" & Method,
               Kind      => Response_Kind,
               Headers   => H_List,
               Timeouts  => T,
               Optional  => Optional);
         end if;
      end;

      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.signed_request",
         Event   => "response",
         Reason  => "signed-http-response",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 677,
         Site    => "xulf-d4dd44ef-8824-4c73-aa9d-5bf27d923d03",
         Extra   =>
           Stabbypossum_Log.Field ("method", Method)
           & Stabbypossum_Log.Field ("url", URL)
           & Stabbypossum_Log.Field ("status", Outcome.Result.Status)
           & Stabbypossum_Log.Field
             ("raw-status", Outcome.Raw_Status)
           & Stabbypossum_Log.Field
             ("content-type", To_String (Outcome.Result.Content_Type))
           & Stabbypossum_Log.Field
             ("response-bytes", Outcome.Response_Bytes)
           & Stabbypossum_Log.Field
             ("response-kind", Response_Kind'Image),
         Required_Fields =>
           "method,url,status,raw-status,content-type,response-bytes,"
           & "response-kind");

      return Outcome.Result;
   exception
      when Error : others =>
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signed_request",
            Event   => "failed",
            Reason  => "exception",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 695,
            Site    => "xulf-f4143ff3-7530-4da6-965d-5c1f1b4b5310",
            Extra   =>
              Stabbypossum_Log.Field ("method", Method)
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field ("status", 599)
              & Stabbypossum_Log.Field
                ("content-type", "n/a")
              & Stabbypossum_Log.Field ("response-bytes", 0)
              & Stabbypossum_Log.Field
                ("response-kind", Response_Kind'Image)
              & Stabbypossum_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error)),
            Required_Fields =>
              "method,url,status,content-type,response-bytes,response-kind,"
              & "error");
         return Empty_HTTP_Result;
   end Signed_Request;

   function Strip_Account_Query (Query : String) return String is
   begin
      return Stabbypossum_URL_Helpers.Strip_Account_Query (Query);
   end Strip_Account_Query;

   procedure Parse_Webfinger_Object
     (Obj   : Stabbypossum_JSON.Value;
      Host  : String;
      Actor : in out Stabbypossum_Storage.Text;
      UID   : in out Stabbypossum_Storage.Text)
   is
   begin
      if Stabbypossum_JSON.Kind (Obj) /= Stabbypossum_JSON.Object_Value then
         return;
      end if;

      if Stabbypossum_JSON.Has_Field (Obj, "subject") then
         declare
            Subject : constant String := String_Field (Obj, "subject");
         begin
            if Subject'Length > 5
              and then Subject (Subject'First .. Subject'First + 4) = "acct:"
            then
               UID := To_Unbounded_String
                 (Subject (Subject'First + 5 .. Subject'Last));
            end if;
         end;
      end if;

      if UID = Null_Unbounded_String
        and then Stabbypossum_JSON.Has_Field (Obj, "aliases")
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Obj, "aliases"))
          = Stabbypossum_JSON.Array_Value
      then
         declare
            Aliases : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Obj, "aliases");
         begin
            for Index in 1 .. Length (Aliases) loop
               declare
                  Alias : constant Stabbypossum_JSON.Value := Get (Aliases, Index);
               begin
                  if Stabbypossum_JSON.Kind (Alias) = Stabbypossum_JSON.String_Value then
                     declare
                        Value : constant String := String'(Stabbypossum_JSON.Get (Alias));
                     begin
                        if Value'Length > 5
                          and then
                            Value (Value'First .. Value'First + 4) = "acct:"
                          and then Ada.Strings.Fixed.Index
                            (Value, Host) /= 0
                        then
                           UID := To_Unbounded_String
                             (Value (Value'First + 5 .. Value'Last));
                           exit;
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
      end if;

      if Stabbypossum_JSON.Has_Field (Obj, "links")
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Obj, "links"))
          = Stabbypossum_JSON.Array_Value
      then
         declare
            Links : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Obj, "links");
         begin
            for Index in 1 .. Length (Links) loop
               declare
                  Link : constant Stabbypossum_JSON.Value := Get (Links, Index);
                  Typ  : constant String := String_Field (Link, "type");
               begin
                  if Stabbypossum_JSON.Kind (Link) = Stabbypossum_JSON.Object_Value
                    and then
                      (Typ = "application/activity+json"
                       or else Typ =
                         "application/ld+json; profile=""https://www.w3.org/ns/activitystreams""")
                  then
                     Actor := To_Unbounded_String (String_Field (Link, "href"));
                     exit;
                  end if;
               end;
            end loop;
         end;
      end if;
   end Parse_Webfinger_Object;

   function Local_Webfinger_Request
     (Config   : Stabbypossum_Server_Config.Server_Config;
      Query    : String;
      Resource : String;
      Host     : String;
      Actor    : in out Stabbypossum_Storage.Text;
      UID      : in out Stabbypossum_Storage.Text) return Integer
   is
      Payload : Stabbypossum_Storage.Text;
      Status : constant Integer :=
        Stabbypossum_Webfinger.Local_JRD (Resource, Config, Payload);
   begin
      if Status >= 200
        and then Status <= 299
        and then To_String (Payload) /= ""
      then
         declare
            Obj : constant Stabbypossum_JSON.Value :=
              Read (To_String (Payload));
         begin
            if Stabbypossum_JSON.Kind (Obj) /= Stabbypossum_JSON.Object_Value then
               return 400;
            end if;

            declare
               Ignored : constant Boolean :=
                 Stabbypossum_Storage.Add_Object
                   (Config, "webfinger:" & Query, Obj);
            begin
               null;
            end;

            Parse_Webfinger_Object (Obj, Host, Actor, UID);
         end;
      end if;

      return Status;
   exception
      when others =>
         return 400;
   end Local_Webfinger_Request;

   --  FEP-c180: a refusal that says what kind it is gets it in the log.
   --  Nothing else changes: a 4xx is final whatever it says.
   procedure Note_Problem (Inbox : String; Result : HTTP_Result) is
      Answer : Stabbypossum_JSON.Value;
   begin
      if Result.Status < 400
        or else Ada.Strings.Fixed.Index
          (To_String (Result.Content_Type), "problem+json") = 0
      then
         return;
      end if;
      Answer := Read (To_String (Result.Payload));
      Stabbypossum_Log.Info_XULF
        (Context => "s2s.deliver",
         Event   => "refused",
         Reason  => "problem-details",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 1,
         Site    => "xulf-39f1a151-9dc2-409b-b4e5-93f27a148401",
         Extra   =>
           Stabbypossum_Log.Field ("inbox", Inbox)
           & Stabbypossum_Log.Field ("status", Result.Status)
           & Stabbypossum_Log.Field
               ("problem-type", String_Field (Answer, "type", "n/a"))
           & Stabbypossum_Log.Field
               ("problem-title", String_Field (Answer, "title", "n/a"))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "inbox,status,problem-type,problem-title,retry");
   exception
      when others =>
         null;
   end Note_Problem;

   function Deliver
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Inbox   : String;
      Payload : String;
      Timeout : Duration := 0.0;
      Sync    : String := "") return HTTP_Result
   is
      Modern : constant Boolean :=
        Stabbypossum_Peer_Capabilities.Accepts_RFC9421 (Config, User, Inbox);
      Result : constant HTTP_Result :=
        Signed_Request
          (Config, User, "POST", Inbox, Payload, Timeout,
           RFC9421 => Modern, Sync => Sync);
   begin
      if not Modern or else Result.Status not in 401 | 403 then
         Note_Problem (Inbox, Result);
         Stabbypossum_Protocol_Health.Note_Delivery (Inbox, Result.Status);
         return Result;
      end if;
      --  It said it verifies them and did not take this one: theirs or
      --  ours, a warning, and the delivery goes the way that works.
      Stabbypossum_Log.Warn_XULF
        (Context => "s2s.deliver",
         Event   => "rfc9421-refused",
         Reason  => "retried-draft-cavage",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("inbox", Inbox)
           & Stabbypossum_Log.Field ("status", Result.Status)
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "inbox,status,retry");
      Stabbypossum_Peer_Capabilities.Refused_RFC9421 (Config, Inbox);
      declare
         Again : constant HTTP_Result := Signed_Request
           (Config, User, "POST", Inbox, Payload, Timeout, Sync => Sync);
      begin
         Note_Problem (Inbox, Again);
         Stabbypossum_Protocol_Health.Note_Delivery (Inbox, Again.Status);
         return Again;
      end;
   end Deliver;

   function Webfinger_Request_Signed
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Query  : String;
      Actor  : out Stabbypossum_Storage.Text;
      UID    : out Stabbypossum_Storage.Text) return Integer
   is
      Host     : Unbounded_String := Null_Unbounded_String;
      Resource : Unbounded_String := Null_Unbounded_String;
      Status   : Integer := 400;
   begin
      Actor := Null_Unbounded_String;
      UID := Null_Unbounded_String;

      if Query'Length >= 8
        and then
          (Query (Query'First .. Query'First + 7) = "https://"
           or else Query (Query'First .. Query'First + 6) = "http://")
      then
         declare
            Start : constant Natural :=
              (if Query (Query'First .. Query'First + 7) = "https://"
               then Query'First + 8
               else Query'First + 7);
            Slash : constant Natural :=
              Ada.Strings.Fixed.Index (Query (Start .. Query'Last), "/");
            Last : constant Natural :=
              (if Slash = 0 then Query'Last else Slash - 1);
         begin
            if Last >= Start then
               Host := To_Unbounded_String (Query (Start .. Last));
               Resource := To_Unbounded_String (Query);
            end if;
         end;
      else
         declare
            Account : constant String := Strip_Account_Query (Query);
            At_Pos  : Natural := 0;
         begin
            for Index in Account'Range loop
               if Account (Index) = '@' then
                  At_Pos := Index;
                  exit;
               end if;
            end loop;

            if At_Pos /= 0 and then At_Pos < Account'Last then
               Host := To_Unbounded_String (Account (At_Pos + 1 .. Account'Last));
               Resource := To_Unbounded_String ("acct:" & Account);
            end if;
         end;
      end if;

      if Host = Null_Unbounded_String
        or else Resource = Null_Unbounded_String
      then
         return 400;
      end if;

      --  A query is somebody's typing, not a URL we built: a host that
      --  is not one is refused here, before an address is made of it,
      --  rather than reaching the outbound guard as if it were our own
      --  mistake.
      if not Stabbypossum_Spool_Envelope_Helpers.Valid_Request_Host
        (To_String (Host))
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.webfinger",
            Event   => "query-rejected",
            Reason  => "invalid-authority",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1,
            Site    => "xulf-4e7b1c92-8d3a-4f60-b5e2-9a1c7d3f0b68",
            Extra   =>
              Stabbypossum_Log.Field ("query-bytes", Query'Length)
              & Stabbypossum_Log.Field ("host-bytes", Length (Host))
              & Stabbypossum_Log.Field ("status", 400)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "query-bytes,host-bytes,status,retry");
         return 400;
      end if;

      declare
         Cached : Stabbypossum_JSON.Value;
      begin
         if Stabbypossum_Storage.Get_Object
           (Config, "webfinger:" & Query, Cached)
         then
            Parse_Webfinger_Object
              (Cached, To_String (Host), Actor, UID);
            return 200;
         end if;
      end;

      if To_String (Host) = To_String (Config.Host) then
         return Local_Webfinger_Request
           (Config, Query, To_String (Resource), To_String (Host), Actor, UID);
      end if;

      declare
         URL : Unbounded_String :=
           To_Unbounded_String
             (To_String (Config.Protocol) & "://" & To_String (Host)
              & "/.well-known/webfinger?resource=" & To_String (Resource));
         Response : HTTP_Result :=
           Signed_Request
             (Config, User, "GET", To_String (URL), Timeout => 6.0,
              Accept_Header => "application/json");
      begin
         if To_String (Config.Protocol) = "http"
           and then Response.Status >= 300
           and then Response.Status <= 399
         then
            URL := To_Unbounded_String
              ("https://" & To_String (Host)
               & "/.well-known/webfinger?resource=" & To_String (Resource));
            Response := Signed_Request
              (Config, User, "GET", To_String (URL), Timeout => 6.0,
               Accept_Header => "application/json");
         end if;

         Status := Response.Status;

         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.webfinger",
            Event   => "request",
            Reason  => "signed-webfinger-request",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 967,
            Site    => "xulf-bfb24e27-0dd9-5fed-ad92-a647c41e4093",
            Extra   =>
              Stabbypossum_Log.Field ("query", Query)
              & Stabbypossum_Log.Field ("url", To_String (URL))
              & Stabbypossum_Log.Field
                ("status",
                 Ada.Strings.Fixed.Trim
                   (Integer'Image (Status), Ada.Strings.Left))
              & Stabbypossum_Log.Field ("signed", "true"),
            Required_Fields => "query,url,status,signed");

         if Status >= 200
           and then Status <= 299
           and then To_String (Response.Payload) /= ""
         then
            declare
               Obj : constant Stabbypossum_JSON.Value :=
                 Read (To_String (Response.Payload));
            begin
               if Stabbypossum_JSON.Kind (Obj) /= Stabbypossum_JSON.Object_Value then
                  return 400;
               end if;

               declare
                  Ignored : constant Boolean :=
                    Stabbypossum_Storage.Add_Object
                      (Config, "webfinger:" & Query, Obj);
               begin
                  null;
               end;

               if Stabbypossum_JSON.Has_Field (Obj, "subject") then
                  declare
                     Subject : constant String := String_Field (Obj, "subject");
                  begin
                     if Subject'Length > 5
                       and then Subject (Subject'First .. Subject'First + 4)
                         = "acct:"
                     then
                        UID := To_Unbounded_String
                          (Subject (Subject'First + 5 .. Subject'Last));
                     end if;
                  end;
               end if;

               if UID = Null_Unbounded_String
                 and then Stabbypossum_JSON.Has_Field (Obj, "aliases")
                 and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Obj, "aliases")) =
                   Stabbypossum_JSON.Array_Value
               then
                  declare
                     Aliases : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Obj, "aliases");
                  begin
                     for Index in 1 .. Length (Aliases) loop
                        declare
                           Alias : constant Stabbypossum_JSON.Value := Get (Aliases, Index);
                        begin
                           if Stabbypossum_JSON.Kind (Alias) = Stabbypossum_JSON.String_Value then
                              declare
                                 Value : constant String := String'(Stabbypossum_JSON.Get (Alias));
                              begin
                                 if Value'Length > 5
                                   and then
                                     Value (Value'First .. Value'First + 4)
                                       = "acct:"
                                   and then Ada.Strings.Fixed.Index
                                     (Value, To_String (Host)) /= 0
                                 then
                                    UID := To_Unbounded_String
                                      (Value (Value'First + 5 .. Value'Last));
                                    exit;
                                 end if;
                              end;
                           end if;
                        end;
                     end loop;
                  end;
               end if;

               if Stabbypossum_JSON.Has_Field (Obj, "links")
                 and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Obj, "links")) =
                   Stabbypossum_JSON.Array_Value
               then
                  declare
                     Links : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Obj, "links");
                  begin
                     for Index in 1 .. Length (Links) loop
                        declare
                           Link : constant Stabbypossum_JSON.Value := Get (Links, Index);
                           Typ  : constant String := String_Field (Link, "type");
                        begin
                           if Stabbypossum_JSON.Kind (Link) = Stabbypossum_JSON.Object_Value
                             and then
                               (Typ = "application/activity+json"
                                or else Typ =
                                  "application/ld+json; profile=""https://www.w3.org/ns/activitystreams""")
                           then
                              Actor := To_Unbounded_String
                                (String_Field (Link, "href"));
                              exit;
                           end if;
                        end;
                     end loop;
                  end;
               end if;
            end;
         end if;
      end;

      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.webfinger",
         Event   => "result",
         Reason  => "signed-webfinger-result",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 1072,
         Site    => "xulf-d664e021-b6be-57b7-9785-85e523076a87",
         Extra   =>
           Stabbypossum_Log.Field ("query", Query)
           & Stabbypossum_Log.Field ("actor", To_String (Actor))
           & Stabbypossum_Log.Field ("uid", To_String (UID))
           & Stabbypossum_Log.Field
             ("status",
              Ada.Strings.Fixed.Trim
                (Integer'Image (Status), Ada.Strings.Left))
           & Stabbypossum_Log.Field ("signed", "true"),
         Required_Fields => "query,actor,uid,status,signed");

      return Status;
   exception
      when Error : others =>
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.webfinger",
            Event   => "failed",
            Reason  => "signed-webfinger-exception",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1083,
            Site    => "xulf-72bc47b9-6627-5b2c-88a0-4ebe9346dd0d",
            Extra   =>
              Stabbypossum_Log.Field ("query", Query)
              & Stabbypossum_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Stabbypossum_Log.Field ("signed", "true")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "query,error,signed,retry");
         return 400;
   end Webfinger_Request_Signed;

   function Webfinger_Request
     (Config : Stabbypossum_Server_Config.Server_Config;
      Query  : String;
      Actor  : out Stabbypossum_Storage.Text;
      UID    : out Stabbypossum_Storage.Text) return Integer
   is
      Host     : Unbounded_String := Null_Unbounded_String;
      Resource : Unbounded_String := Null_Unbounded_String;
      Status   : Integer := 400;
      Headers  : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
   begin
      Actor := Null_Unbounded_String;
      UID := Null_Unbounded_String;

      if Query'Length >= 8
        and then
          (Query (Query'First .. Query'First + 7) = "https://"
           or else Query (Query'First .. Query'First + 6) = "http://")
      then
         declare
            Start : constant Natural :=
              (if Query (Query'First .. Query'First + 7) = "https://"
               then Query'First + 8
               else Query'First + 7);
            Slash : constant Natural :=
              Ada.Strings.Fixed.Index (Query (Start .. Query'Last), "/");
            Last : constant Natural :=
              (if Slash = 0 then Query'Last else Slash - 1);
         begin
            if Last >= Start then
               Host := To_Unbounded_String (Query (Start .. Last));
               Resource := To_Unbounded_String (Query);
            end if;
         end;
      else
         declare
            Account : constant String := Strip_Account_Query (Query);
            At_Pos  : Natural := 0;
         begin
            for Index in Account'Range loop
               if Account (Index) = '@' then
                  At_Pos := Index;
                  exit;
               end if;
            end loop;

            if At_Pos /= 0 and then At_Pos < Account'Last then
               Host := To_Unbounded_String (Account (At_Pos + 1 .. Account'Last));
               Resource := To_Unbounded_String ("acct:" & Account);
            end if;
         end;
      end if;

      if Host = Null_Unbounded_String
        or else Resource = Null_Unbounded_String
      then
         return 400;
      end if;

      --  A query is somebody's typing, not a URL we built: a host that
      --  is not one is refused here, before an address is made of it,
      --  rather than reaching the outbound guard as if it were our own
      --  mistake.
      if not Stabbypossum_Spool_Envelope_Helpers.Valid_Request_Host
        (To_String (Host))
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.webfinger",
            Event   => "query-rejected",
            Reason  => "invalid-authority",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1,
            Site    => "xulf-b21f6d07-3c95-4a8e-9e41-5d0c7a2f8e13",
            Extra   =>
              Stabbypossum_Log.Field ("query-bytes", Query'Length)
              & Stabbypossum_Log.Field ("host-bytes", Length (Host))
              & Stabbypossum_Log.Field ("status", 400)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "query-bytes,host-bytes,status,retry");
         return 400;
      end if;

      declare
         Cached : Stabbypossum_JSON.Value;
      begin
         if Stabbypossum_Storage.Get_Object
           (Config, "webfinger:" & Query, Cached)
         then
            Parse_Webfinger_Object
              (Cached, To_String (Host), Actor, UID);
            return 200;
         end if;
      end;

      if To_String (Host) = To_String (Config.Host) then
         return Local_Webfinger_Request
           (Config, Query, To_String (Resource), To_String (Host), Actor, UID);
      end if;

      Stabbypossum_HTTP_Fields.Add (Headers, "accept", "application/json");
      Stabbypossum_HTTP_Fields.Add
        (Headers, "user-agent", Stabbypossum_Version.Runtime_Product_Token);

      declare
         URL : constant String :=
           To_String (Config.Protocol) & "://" & To_String (Host)
           & "/.well-known/webfinger?resource=" & To_String (Resource);
      begin
         if not Outbound_URL_Allowed (URL, "webfinger") then
            return 400;
         end if;

         declare
            Outcome : constant Guarded_Fetch_Outcome :=
              Guarded_HTTP_Fetch
                (Method    => "GET",
                 URL       => URL,
                 Operation => "webfinger",
                 Kind      => Stabbypossum_HTTP_Out_Helpers.Webfinger_JSON_Response,
                 Headers   => Headers,
                 Timeouts  => 6.0);
            Response : constant HTTP_Result := Outcome.Result;
         begin
            Status := (if Response.Status = 0 then 400 else Response.Status);

            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.webfinger",
               Event   => "request",
               Reason  => "unsigned-webfinger-request",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1196,
               Site    => "xulf-4c69501b-350e-53a8-8b65-f19e8852e407",
               Extra   =>
                 Stabbypossum_Log.Field ("query", Query)
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field
                   ("status",
                    Ada.Strings.Fixed.Trim
                      (Integer'Image (Status), Ada.Strings.Left))
                 & Stabbypossum_Log.Field ("signed", "false"),
               Required_Fields => "query,url,status,signed");

            if Status >= 200
              and then Status <= 299
              and then To_String (Response.Payload) /= ""
            then
               declare
                  Obj : constant Stabbypossum_JSON.Value :=
                    Read (To_String (Response.Payload));
               begin
                  if Stabbypossum_JSON.Kind (Obj) /= Stabbypossum_JSON.Object_Value then
                     return 400;
                  end if;

                  declare
                     Ignored : constant Boolean :=
                       Stabbypossum_Storage.Add_Object
                         (Config, "webfinger:" & Query, Obj);
                  begin
                     null;
                  end;

                  if Stabbypossum_JSON.Has_Field (Obj, "subject") then
                     declare
                        Subject : constant String :=
                          String_Field (Obj, "subject");
                     begin
                        if Subject'Length > 5
                          and then
                            Subject (Subject'First .. Subject'First + 4)
                              = "acct:"
                        then
                           UID := To_Unbounded_String
                             (Subject (Subject'First + 5 .. Subject'Last));
                        end if;
                     end;
                  end if;

                  if UID = Null_Unbounded_String
                    and then Stabbypossum_JSON.Has_Field (Obj, "aliases")
                    and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Obj, "aliases")) =
                      Stabbypossum_JSON.Array_Value
                  then
                     declare
                        Aliases : constant Stabbypossum_JSON.Value
                          := Stabbypossum_JSON.Field (Obj, "aliases");
                     begin
                        for Index in 1 .. Length (Aliases) loop
                           declare
                              Alias : constant Stabbypossum_JSON.Value :=
                                Get (Aliases, Index);
                           begin
                              if Stabbypossum_JSON.Kind (Alias) = Stabbypossum_JSON.String_Value then
                                 declare
                                    Value : constant String :=
                                      String'(Stabbypossum_JSON.Get (Alias));
                                 begin
                                    if Value'Length > 5
                                      and then
                                        Value
                                          (Value'First .. Value'First + 4)
                                          = "acct:"
                                      and then Ada.Strings.Fixed.Index
                                        (Value, To_String (Host)) /= 0
                                    then
                                       UID := To_Unbounded_String
                                         (Value
                                            (Value'First + 5 .. Value'Last));
                                       exit;
                                    end if;
                                 end;
                              end if;
                           end;
                        end loop;
                     end;
                  end if;

                  if Stabbypossum_JSON.Has_Field (Obj, "links")
                    and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Obj, "links")) =
                      Stabbypossum_JSON.Array_Value
                  then
                     declare
                        Links : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Obj, "links");
                     begin
                        for Index in 1 .. Length (Links) loop
                           declare
                              Link : constant Stabbypossum_JSON.Value := Get (Links, Index);
                              Typ  : constant String :=
                                String_Field (Link, "type");
                           begin
                              if Stabbypossum_JSON.Kind (Link) = Stabbypossum_JSON.Object_Value
                                and then
                                  (Typ = "application/activity+json"
                                   or else Typ =
                                     "application/ld+json; profile=""https://www.w3.org/ns/activitystreams""")
                              then
                                 Actor := To_Unbounded_String
                                   (String_Field (Link, "href"));
                                 exit;
                              end if;
                           end;
                        end loop;
                     end;
                  end if;
               end;
            end if;
         end;
      end;

      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.webfinger",
         Event   => "result",
         Reason  => "unsigned-webfinger-result",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 1309,
         Site    => "xulf-217f8441-ae20-5897-8b7e-c3cabafb2925",
         Extra   =>
           Stabbypossum_Log.Field ("query", Query)
           & Stabbypossum_Log.Field ("actor", To_String (Actor))
           & Stabbypossum_Log.Field ("uid", To_String (UID))
           & Stabbypossum_Log.Field
             ("status",
              Ada.Strings.Fixed.Trim
                (Integer'Image (Status), Ada.Strings.Left))
           & Stabbypossum_Log.Field ("signed", "false"),
         Required_Fields => "query,actor,uid,status,signed");

      return Status;
   exception
      when Error : others =>
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.webfinger",
            Event   => "failed",
            Reason  => "unsigned-webfinger-exception",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1320,
            Site    => "xulf-69b55fc6-075c-5a0f-b9d4-f850500c5b48",
            Extra   =>
              Stabbypossum_Log.Field ("query", Query)
              & Stabbypossum_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Stabbypossum_Log.Field ("signed", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "query,error,signed,retry");
         return 400;
   end Webfinger_Request;

   function Unsigned_GET
     (URL : String; Optional : Boolean := False) return HTTP_Result is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
   begin
      Stabbypossum_HTTP_Fields.Add
        (Headers, "accept", "application/activity+json");
      Stabbypossum_HTTP_Fields.Add
        (Headers, "user-agent", Stabbypossum_Version.Product_Token);

      return Guarded_HTTP_Fetch
        (Method    => "GET",
         URL       => URL,
         Operation => "unsigned-get",
         Kind      => Stabbypossum_HTTP_Out_Helpers.Activity_JSON_Response,
         Headers   => Headers,
         Timeouts  => 0.0,
         Optional  => Optional).Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Unsigned_GET;

   function Plain_Post_JSON
     (URL     : String;
      Payload : String;
      Timeout : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add (Headers, "accept", "application/json");
      Stabbypossum_HTTP_Fields.Add
        (Headers, "user-agent", Stabbypossum_Version.Product_Token);

      return Guarded_HTTP_Fetch
        (Method       => "POST",
         URL          => URL,
         Operation    => "plain-post-json",
         Kind         => Stabbypossum_HTTP_Out_Helpers.Generic_JSON_Response,
         Headers      => Headers,
         Timeouts     => T,
         Payload      => Payload,
         Content_Type => "application/json").Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Post_JSON;

   function Plain_Post_Form
     (URL        : String;
      Payload    : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add (Headers, "user-agent", User_Agent);
      Stabbypossum_HTTP_Fields.Add
        (Headers, "accept", "application/json, text/html, text/plain");

      return Guarded_HTTP_Fetch
        (Method       => "POST",
         URL          => URL,
         Operation    => "plain-post-form",
         Kind         => Stabbypossum_HTTP_Out_Helpers.Delivery_Response,
         Headers      => Headers,
         Timeouts     => T,
         Payload      => Payload,
         Content_Type => "application/x-www-form-urlencoded").Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Post_Form;

   function Plain_Post_Text
     (URL        : String;
      Payload    : String;
      Bearer     : String := "";
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add (Headers, "user-agent", User_Agent);

      if Bearer /= "" then
         Stabbypossum_HTTP_Fields.Add (Headers, "Authorization", "Bearer " & Bearer);
      end if;

      return Guarded_HTTP_Fetch
        (Method       => "POST",
         URL          => URL,
         Operation    => "plain-post-text",
         Kind         => Stabbypossum_HTTP_Out_Helpers.Text_Response,
         Headers      => Headers,
         Timeouts     => T,
         Payload      => Payload,
         Content_Type => "text/plain").Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Post_Text;

   function Plain_Head_HTML
     (URL        : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add (Headers, "accept", "text/html");
      Stabbypossum_HTTP_Fields.Add (Headers, "user-agent", User_Agent);

      return Guarded_HTTP_Fetch
        (Method    => "HEAD",
         URL       => URL,
         Operation => "plain-head-html",
         Kind      => Stabbypossum_HTTP_Out_Helpers.HTML_Response,
         Headers   => Headers,
         Timeouts  => T).Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Head_HTML;

   function Plain_Get_HTML
     (URL        : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add (Headers, "accept", "text/html");
      Stabbypossum_HTTP_Fields.Add (Headers, "user-agent", User_Agent);

      return Guarded_HTTP_Fetch
        (Method    => "GET",
         URL       => URL,
         Operation => "plain-get-html",
         Kind      => Stabbypossum_HTTP_Out_Helpers.HTML_Response,
         Headers   => Headers,
         Timeouts  => T).Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Get_HTML;

   function Plain_Get_JSON
     (URL        : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add (Headers, "accept", "application/json");
      Stabbypossum_HTTP_Fields.Add (Headers, "user-agent", User_Agent);

      return Guarded_HTTP_Fetch
        (Method    => "GET",
         URL       => URL,
         Operation => "plain-get-json",
         Kind      => Stabbypossum_HTTP_Out_Helpers.Generic_JSON_Response,
         Headers   => Headers,
         Timeouts  => T).Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Get_JSON;

   function Plain_Get_RSS
     (URL     : String;
      Etag    : String := "";
      Timeout : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add (Headers, "accept", "application/rss+xml");
      Stabbypossum_HTTP_Fields.Add
        (Headers, "user-agent", Stabbypossum_Version.Runtime_Product_Token);

      if Etag /= "" then
         Stabbypossum_HTTP_Fields.Add (Headers, "if-none-match", Etag);
      end if;

      return Guarded_HTTP_Fetch
        (Method    => "GET",
         URL       => URL,
         Operation => "plain-get-rss",
         Kind      => Stabbypossum_HTTP_Out_Helpers.RSS_Response,
         Headers   => Headers,
         Timeouts  => T).Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Get_RSS;

   function Plain_Get_Feed
     (URL           : String;
      Etag          : String := "";
      Last_Modified : String := "";
      Timeout       : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add
        (Headers,
         "accept",
         "application/rss+xml, application/atom+xml, application/json,"
         & " application/xml, text/xml;q=0.9");
      Stabbypossum_HTTP_Fields.Add
        (Headers, "user-agent", Stabbypossum_Version.Runtime_Product_Token);
      if Etag /= "" then
         Stabbypossum_HTTP_Fields.Add (Headers, "if-none-match", Etag);
      end if;
      if Last_Modified /= "" then
         Stabbypossum_HTTP_Fields.Add (Headers, "if-modified-since", Last_Modified);
      end if;

      return Guarded_HTTP_Fetch
        (Method    => "GET",
         URL       => URL,
         Operation => "plain-get-feed",
         Kind      => Stabbypossum_HTTP_Out_Helpers.Feed_Response,
         Headers   => Headers,
         Timeouts  => T).Result;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Get_Feed;

   procedure Plain_Stream_Feed
     (URL            : String;
      Result         : out HTTP_Result;
      Process_Called : out Boolean;
      Process        : not null access procedure
        (Connection   : aliased in out Native_HTTP_Client.Stream;
         Content_Type : String);
      Etag           : String := "";
      Last_Modified  : String := "";
      Timeout        : Duration := 0.0)
   is
      Headers : Stabbypossum_HTTP_Fields.List;
      Connection : aliased Native_HTTP_Client.Stream;
      Milliseconds : constant Natural :=
        (if Timeout <= 0.0 or else Timeout >= Duration (Natural'Last / 1_000)
         then 0 else Natural (Timeout * 1_000));
   begin
      Result := Empty_HTTP_Result;
      Process_Called := False;
      if not Outbound_URL_Allowed (URL, "plain-stream-feed") then return; end if;
      Stabbypossum_HTTP_Fields.Add (Headers, "accept",
        "application/rss+xml, application/atom+xml, application/json,"
        & " application/xml, text/xml;q=0.9");
      Stabbypossum_HTTP_Fields.Add (Headers, "user-agent", Stabbypossum_Version.Runtime_Product_Token);
      if Etag /= "" then Stabbypossum_HTTP_Fields.Add (Headers, "if-none-match", Etag); end if;
      if Last_Modified /= "" then
         Stabbypossum_HTTP_Fields.Add (Headers, "if-modified-since", Last_Modified);
      end if;
      if Recent_Timeouts.Holding (Stabbypossum_URL_Helpers.Hostname_From_URL (URL)) then
         Stabbypossum_Remote_Failure.Note
           ("feed-unreachable", Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
         return;
      end if;
      declare
         Raw : constant Native_HTTP_Fetch.Outcome := Native_HTTP_Fetch.Fetch
           (URL, Native_HTTP_Client.Get, Headers, "", "", Milliseconds, 0,
            Allow_Test_Loopback => Loopback_Outbound_Allowed, Sink => Connection'Access);
         use type Native_HTTP_Client.Result;
      begin
         if Raw.Status = Native_HTTP_Client.Timed_Out then
            Recent_Timeouts.Note (Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
         elsif Raw.Status = Native_HTTP_Client.OK then
            Recent_Timeouts.Forget (Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
         end if;
         if Raw.Status /= Native_HTTP_Client.OK then
            if Raw.Status in Native_HTTP_Client.Timed_Out
                           | Native_HTTP_Client.TLS_Error
                           | Native_HTTP_Client.Transport_Error
            then
               Stabbypossum_Remote_Failure.Note
                 ("feed-unreachable",
                  Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
            end if;
            return;
         end if;
         if Stabbypossum_Remote_Failure.Transient_Status (Raw.HTTP_Status) then
            Stabbypossum_Remote_Failure.Note
              ("http-" & Ada.Strings.Fixed.Trim (Natural'Image (Raw.HTTP_Status), Ada.Strings.Left),
               Stabbypossum_URL_Helpers.Hostname_From_URL (URL));
         end if;
      declare
         Status : constant Integer :=
           Raw.HTTP_Status;
         Content_Type : constant String := Stabbypossum_HTTP_Fields.Get_Values (Raw.Headers, "content-type");
         Link : constant String := Stabbypossum_HTTP_Fields.Get_Values (Raw.Headers, "link");
         Response_Etag : constant String :=
           Stabbypossum_HTTP_Fields.Get_Values (Raw.Headers, "etag");
         Response_Last_Modified : constant String :=
           Stabbypossum_HTTP_Fields.Get_Values (Raw.Headers, "last-modified");
         Response_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Trusted_Response
             (Status, Content_Type, 0,
              Stabbypossum_HTTP_Out_Helpers.Feed_Response);
         Link_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Safe_Header_Value (Link);
         Etag_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Safe_Header_Value
             (Response_Etag, Limit => 1024);
         Last_Modified_OK : constant Boolean :=
           Stabbypossum_HTTP_Out_Helpers.Is_Safe_Header_Value
             (Response_Last_Modified, Limit => 1024);
      begin
         Result :=
           (Status        => Status,
            Content_Type  => To_Unbounded_String (Content_Type),
            Link          => To_Unbounded_String (if Link_OK then Link else ""),
            Etag          => To_Unbounded_String
              (if Etag_OK then Response_Etag else ""),
            Last_Modified => To_Unbounded_String
              (if Last_Modified_OK then Response_Last_Modified else ""),
            Payload       => Null_Unbounded_String);

         if Response_OK and then Link_OK and then Etag_OK
           and then Last_Modified_OK and then Status in 200 .. 299
         then
            Process_Called := True;
            Process (Connection, Content_Type);
         elsif not Response_OK or else not Link_OK or else not Etag_OK
           or else not Last_Modified_OK
         then
            --  The site's doing, not ours: a page where a feed was asked
            --  for is what an administrator adding a feed by its page
            --  meets every time.
            Stabbypossum_Log.Warn_XULF
              (Context => "s2s.http",
               Event   => "response-rejected",
               Reason  => "untrusted-stream-feed-response",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1,
               Site    => "xulf-429540b2-a1ce-4493-9d38-14b37d50691a",
               Extra   =>
                 Stabbypossum_Log.Field ("operation", "plain-stream-feed")
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field ("status", Status)
                 & Stabbypossum_Log.Field ("content-type", Content_Type)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "operation,url,status,content-type,retry");
         end if;
      end;

      end;
   exception
      when others => null; -- Connection finalization closes the transfer even on early parser exit.
   end Plain_Stream_Feed;

   function Plain_Get_Image
     (URL       : String;
      Max_Bytes : Positive;
      Timeout   : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List :=
        Stabbypossum_HTTP_Fields.Empty_List;
   begin
      Stabbypossum_HTTP_Fields.Add
        (Headers, "accept",
         "image/avif,image/webp,image/gif,image/png,image/jpeg;q=0.8");
      Stabbypossum_HTTP_Fields.Add
        (Headers, "user-agent", Stabbypossum_Version.Runtime_Product_Token);
      declare
         Raw : constant Guarded_Raw_Outcome :=
           Guarded_Raw_Fetch
             (Method    => "GET",
              URL       => URL,
              Operation => "plain-get-image",
              Cap       => Max_Bytes,
              Headers   => Headers,
              Timeouts  => Timeout);
      begin
         if not Raw.Fetched then
            return Empty_HTTP_Result;
         end if;
         declare
            Kind : constant String :=
              Ada.Characters.Handling.To_Lower
                (To_String (Raw.Content_Type));
            Bare : constant String :=
              (if Ada.Strings.Fixed.Index (Kind, ";") > 0
               then Ada.Strings.Fixed.Trim
                 (Kind (Kind'First .. Ada.Strings.Fixed.Index (Kind, ";") - 1),
                  Ada.Strings.Both)
               else Ada.Strings.Fixed.Trim (Kind, Ada.Strings.Both));
         begin
            if Raw.Raw_Status not in 200 .. 299
              or else Bare not in "image/jpeg" | "image/png" | "image/gif"
                                | "image/webp" | "image/avif" | "image/x-icon"
                                | "image/vnd.microsoft.icon"
              or else Raw.Actual_Length not in 1 .. Max_Bytes
            then
               Stabbypossum_Log.Info_XULF
                 (Context => "s2s.image",
                  Event   => "refused",
                  Reason  => "not-an-image-within-limits",
                  File    => "src/activitypub/stabbypossum_s2s_http.adb",
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("url", URL)
                    & Stabbypossum_Log.Field ("status", Raw.Raw_Status)
                    & Stabbypossum_Log.Field ("content-type", Bare)
                    & Stabbypossum_Log.Field ("bytes", Raw.Actual_Length)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "url,status,content-type,bytes,retry");
               return Empty_HTTP_Result (Raw.Raw_Status);
            end if;
            return
              (Status => Raw.Raw_Status,
               Content_Type => To_Unbounded_String (Bare),
               Link => Null_Unbounded_String,
               Etag => Null_Unbounded_String,
               Last_Modified => Null_Unbounded_String,
               Payload => Raw.Body_Text);
         end;
      end;
   exception
      when others =>
         return Empty_HTTP_Result;
   end Plain_Get_Image;

   function Plain_Get_Remote_Emoji
     (URL     : String;
      Timeout : Duration := 0.0) return HTTP_Result
   is
      Headers : Stabbypossum_HTTP_Fields.List := Stabbypossum_HTTP_Fields.Empty_List;
      T : constant Duration :=
        (if Timeout = 0.0 then 0.0
         else Timeout);
   begin
      Stabbypossum_HTTP_Fields.Add
        (Headers,
         "accept",
         "image/avif,image/webp,image/gif,image/png,image/jpeg;q=0.8");
      Stabbypossum_HTTP_Fields.Add
        (Headers, "user-agent", Stabbypossum_Version.Runtime_Product_Token);

      declare
         Raw : constant Guarded_Raw_Outcome :=
           Guarded_Raw_Fetch
             (Method    => "GET",
              URL       => URL,
              Operation => "plain-get-remote-emoji",
              Cap       => Stabbypossum_Remote_Emoji_Helpers.Max_Remote_Emoji_Bytes,
              Headers   => Headers,
              Timeouts  => T);
      begin
         if not Raw.Fetched then
            return Empty_HTTP_Result;
         end if;

         declare
            Raw_Status : constant Integer := Raw.Raw_Status;
            Content_Type : constant String := To_String (Raw.Content_Type);
            Check : constant
              Stabbypossum_Remote_Emoji_Helpers.Remote_Emoji_Check_Result :=
                Stabbypossum_Remote_Emoji_Helpers.Check_Remote_Emoji
                  (":remote:", URL, Content_Type, Raw.Actual_Length);
            Accepted : constant Boolean :=
              Raw_Status in 200 .. 299
              and then
                Stabbypossum_Remote_Emoji_Helpers.Remote_Emoji_Accepted (Check);
         begin
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.remote_emoji",
               Event   => "response",
               Reason  =>
                 (if Accepted then "remote-emoji-response-accepted"
                  elsif Raw_Status not in 200 .. 299
                  then "remote-emoji-http-status"
                  else "remote-emoji-policy-rejected"),
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1649,
               Site    => "xulf-9c4a8d10-3f47-4e79-8f39-697104b214b0",
               Extra   =>
                 Stabbypossum_Log.Field ("operation", "plain-get-remote-emoji")
                 & Stabbypossum_Log.Field ("url", URL)
                 & Stabbypossum_Log.Field
                   ("status",
                    Ada.Strings.Fixed.Trim
                      (Integer'Image (Raw_Status), Ada.Strings.Left))
                 & Stabbypossum_Log.Field ("content-type", Content_Type)
                 & Stabbypossum_Log.Field ("response-bytes", Raw.Actual_Length)
                 & Stabbypossum_Log.Field
                   ("accepted", (if Accepted then "true" else "false"))
                 & Stabbypossum_Log.Field
                   ("policy-status",
                    Stabbypossum_Remote_Emoji_Helpers.Remote_Emoji_Check_Status'Image
                      (Check.Status))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "operation,url,status,content-type,response-bytes,accepted,"
                 & "policy-status,retry");

            if not Accepted then
               return Empty_HTTP_Result (Raw_Status);
            end if;

            return
              (Status => Raw_Status,
               Content_Type => To_Unbounded_String (Content_Type),
               Link => Null_Unbounded_String,
               Etag => Null_Unbounded_String,
               Last_Modified => Null_Unbounded_String,
               Payload => Raw.Body_Text);
         end;
      end;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "s2s.remote_emoji",
            Event   => "fetch-failed",
            Reason  => "remote-emoji-fetch-exception",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1705,
            Extra   =>
              Stabbypossum_Log.Field ("operation", "plain-get-remote-emoji")
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "false"));
         return Empty_HTTP_Result;
   end Plain_Get_Remote_Emoji;

   function Valid_Status (Status : Integer) return Boolean is
   begin
      return Status >= 200 and then Status <= 299;
   end Valid_Status;

   function ActivityPub_Request
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      URL     : String;
      Data    : out Stabbypossum_JSON.Value) return Integer
   is
      Garbage : Boolean;
   begin
      return ActivityPub_Request (Config, User, URL, Data, Garbage);
   end ActivityPub_Request;

   function ActivityPub_Request
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      URL     : String;
      Data    : out Stabbypossum_JSON.Value;
      Garbage : out Boolean;
      Optional : Boolean := False) return Integer
   is
      Result : HTTP_Result :=
        Signed_Request (Config, User, "GET", URL, Optional => Optional);
   begin
      Data := Stabbypossum_JSON.Create_Null;
      Garbage := False;

      --  An error of the server's own is asked again unsigned.  A timeout
      --  (599) or no answer at all (0) is not: a host that did not answer
      --  the first time would only be waited on a second time.
      if Result.Status >= 500 and then Result.Status <= 598 then
         Result := Unsigned_GET (URL, Optional);
      end if;

      --  A 2xx whose body is not an ActivityPub document is the remote
      --  answering with something else: Garbage says so to the callers
      --  that judge whether it speaks the protocol.
      if Valid_Status (Result.Status) then
         if To_String (Result.Content_Type) = ""
           or else To_String (Result.Payload) = ""
         then
            Garbage := True;
            return 400;
         end if;

         if not Stabbypossum_HTTP_In_Helpers.Is_Activity_JSON_Content_Type
           (To_String (Result.Content_Type))
         then
            Garbage := True;
            return 500;
         end if;

         Data := Read (To_String (Result.Payload));
         Garbage := Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value;
      end if;

      return Result.Status;
   exception
      when others =>
         Data := Stabbypossum_JSON.Create_Null;
         Garbage := Valid_Status (Result.Status);
         return 400;
   end ActivityPub_Request;

   function Actor_Get_Collections
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : Stabbypossum_JSON.Value;
      Throttle : Boolean := False) return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Actor;

      function Numeric_Field (Name : String) return Boolean is
      begin
         return Stabbypossum_JSON.Has_Field (Result, Name)
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Result, Name))
             = Stabbypossum_JSON.Integer_Value;
      end Numeric_Field;

      pragma Unreferenced (Throttle);

      --  The three counts are asked at once: each request answers into a
      --  slot of its own, and the fields are set one after the other once
      --  all have come back.  Throttle, a pause between the three, went
      --  with them going one at a time.
      type Slot is record
         URL   : Ada.Strings.Unbounded.Unbounded_String;
         Count : Integer := 0;
         Found : Boolean := False;
      end record;
      Slots : array (1 .. 3) of Slot;

      function Name_Of (Index : Positive) return String is
        (case Index is
           when 1 => "followers", when 2 => "following", when others => "outbox");
      function Count_Of (Index : Positive) return String is
        (case Index is
           when 1 => "followers_count", when 2 => "following_count",
           when others => "statuses_count");

      procedure Fetch_Count (Index : Positive) is
         URL : constant String := To_String (Slots (Index).URL);
         Collection : Stabbypossum_JSON.Value;
         Status : Integer;
         Garbage : Boolean;
      begin
         if URL = "" then
            return;
         end if;

         Status := ActivityPub_Request
           (Config, User, URL, Collection, Garbage, Optional => True);

         if Valid_Status (Status)
           and then Stabbypossum_JSON.Kind (Collection) = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Has_Field (Collection, "totalItems")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Collection, "totalItems")) =
             Stabbypossum_JSON.Integer_Value
         then
            Slots (Index).Count := Integer_Field (Collection, "totalItems");
            Slots (Index).Found := True;
         end if;
      exception
         when others =>
            null;
      end Fetch_Count;
   begin
      if Stabbypossum_JSON.Kind (Result) /= Stabbypossum_JSON.Object_Value then
         return Result;
      end if;

      for Index in Slots'Range loop
         if not Numeric_Field (Count_Of (Index)) then
            Slots (Index).URL :=
              To_Unbounded_String (String_Field (Result, Name_Of (Index)));
         end if;
      end loop;
      Stabbypossum_Fetch_Pool.Run_All (Slots'Length, Fetch_Count'Access);
      for Index in Slots'Range loop
         if Slots (Index).Found then
            Stabbypossum_JSON.Set_Field
              (Result, Count_Of (Index), Slots (Index).Count);
         end if;
      end loop;
      return Result;
   end Actor_Get_Collections;

   function Actor_Get_Collections_Unsigned
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value
   is
      pragma Unreferenced (Config);
      Result : Stabbypossum_JSON.Value := Actor;

      function Numeric_Field (Name : String) return Boolean is
      begin
         return Stabbypossum_JSON.Has_Field (Result, Name)
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Result, Name))
             = Stabbypossum_JSON.Integer_Value;
      end Numeric_Field;

      procedure Fetch_Count
        (URL_Field   : String;
         Count_Field : String)
      is
         URL : constant String := String_Field (Result, URL_Field);
         Response : HTTP_Result;
         Collection : Stabbypossum_JSON.Value;
      begin
         if URL = "" or else Numeric_Field (Count_Field) then
            return;
         end if;

         Response := Unsigned_GET (URL, Optional => True);

         if Valid_Status (Response.Status)
           and then Stabbypossum_HTTP_In_Helpers.Is_Activity_JSON_Content_Type
             (To_String (Response.Content_Type))
           and then To_String (Response.Payload) /= ""
         then
            Collection := Read (To_String (Response.Payload));

            if Stabbypossum_JSON.Kind (Collection) = Stabbypossum_JSON.Object_Value
              and then Stabbypossum_JSON.Has_Field (Collection, "totalItems")
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Collection, "totalItems")) =
                Stabbypossum_JSON.Integer_Value
            then
               Stabbypossum_JSON.Set_Field (Result, Count_Field, Integer_Field (Collection, "totalItems"));
            end if;
         end if;
      exception
         when others =>
            null;
      end Fetch_Count;
   begin
      if Stabbypossum_JSON.Kind (Result) /= Stabbypossum_JSON.Object_Value then
         return Result;
      end if;

      Fetch_Count ("followers", "followers_count");
      Fetch_Count ("following", "following_count");
      Fetch_Count ("outbox", "statuses_count");
      return Result;
   end Actor_Get_Collections_Unsigned;

   function Cached_Actor_Valid
     (Actor : Stabbypossum_JSON.Value) return Boolean
   is
   begin
      --  A placeholder only stands in for an actor nobody fetched yet,
      --  so a page can show it: it has no key, and a signature checked
      --  against it would fail.  It is a miss here, and the real actor
      --  is fetched and replaces it.
      return Stabbypossum_JSON.Kind (Actor) = Stabbypossum_JSON.Object_Value
        and then String_Field (Actor, "id") /= ""
        and then String_Field (Actor, "type") /= ""
        and then not Stabbypossum_Storage.Is_Placeholder (Actor);
   end Cached_Actor_Valid;

   function Last_URL_Component (URL : String) return String is
   begin
      return Stabbypossum_URL_Helpers.Last_URL_Component (URL);
   end Last_URL_Component;

   function Local_Actor_Request
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String;
      Data   : out Stabbypossum_JSON.Value) return Integer
   is
      Baseurl : constant String := To_String (Config.Baseurl);
      UID     : constant String := Last_URL_Component (Actor);
      Local   : Stabbypossum_Storage.User;
   begin
      if not Starts_With (Actor, Baseurl) then
         return 0;
      end if;

      if Stabbypossum_Storage.Open_User (Config, UID, Local) then
         Data :=
           Stabbypossum_JSON.Read
             (Stabbypossum_Actor.Actor_JSON (Local, Config));
         return 200;
      end if;

      Data := Stabbypossum_JSON.Create_Null;
      return 404;
   end Local_Actor_Request;

   --  The counts Actor_Get_Collections adds, and the mark the refresh
   --  leaves when it asked and could not have them.
   Counts_Fields : constant array (1 .. 4) of access constant String :=
     [new String'("followers_count"), new String'("following_count"),
      new String'("statuses_count"), new String'("instance_counts_asked")];

   --  The counts a key fetch left out (see Actor_Request): asked by the
   --  actor-refresh queue, on the admin's behalf, after the peer's POST
   --  has had its answer.
   procedure Queue_Counts
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String)
   is
      Admin : Stabbypossum_Storage.User;
   begin
      if Config.Admin_Account = Null_Unbounded_String then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor",
            Event   => "counts-not-queued",
            Reason  => "no-admin-account",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1,
            Site    => "xulf-7a3d5e91-2c4b-4f68-8e17-b9c0d6a4f253",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("retry", "false"));
      elsif not Stabbypossum_Storage.Open_User
        (Config, To_String (Config.Admin_Account), Admin)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "s2s.actor",
            Event   => "counts-not-queued",
            Reason  => "admin-account-unreadable",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1,
            Site    => "xulf-9d4f2b67-1e8a-4c35-b6d0-7a2e5c9f3b18",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field
                  ("admin", To_String (Config.Admin_Account))
              & Stabbypossum_Log.Field ("retry", "false"));
      elsif not Stabbypossum_Storage.Enqueue_Actor_Refresh (Admin, Actor) then
         --  The publisher said why, at ERR unless it was a race.
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor",
            Event   => "counts-not-queued",
            Reason  => "actor-refresh-enqueue-failed",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1,
            Site    => "xulf-0e8b6c2f-5d1a-4e93-a7b4-3f9d2c8e6a15",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("retry", "false"));
      end if;
   end Queue_Counts;

   --  A key fetch overwrites the cached actor without asking its counts:
   --  the counts it had (or the mark that they were asked and could not
   --  be had) are carried into the new copy.  True when there was
   --  something to carry, so the counts need not be asked again: a key
   --  fetched again and again (a forged keyId, a rotation) would
   --  otherwise strip them and queue a refresh every time.
   function Carry_Counts
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String;
      Data   : in out Stabbypossum_JSON.Value) return Boolean
   is
      Previous : Stabbypossum_JSON.Value;
      Carried  : Boolean := False;
   begin
      if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_Storage.Get_Object (Config, Actor, Previous)
        or else Stabbypossum_JSON.Kind (Previous) /= Stabbypossum_JSON.Object_Value
      then
         return False;
      end if;
      for Name of Counts_Fields loop
         if Stabbypossum_JSON.Has_Field (Previous, Name.all)
           and then not Stabbypossum_JSON.Has_Field (Data, Name.all)
         then
            Stabbypossum_JSON.Set_Field
              (Data, Name.all,
               Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Previous, Name.all)));
            Carried := True;
         end if;
      end loop;
      return Carried;
   end Carry_Counts;

   function Actor_Request
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Data   : out Stabbypossum_JSON.Value;
      Fresh  : Boolean := False;
      Counts : Boolean := True) return Integer
   is
      Carried : Boolean := False;
      Status : Integer;
      Garbage : Boolean;
   begin
      Status := Local_Actor_Request (Config, Actor, Data);
      if Status /= 0 then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor",
            Event   => "request",
            Reason  => "local-actor",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1767,
            Site    => "xulf-a77acfea-923b-4236-9c04-166da0ff500d",
            Extra   =>
              Stabbypossum_Log.Field ("source", "local")
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field
                ("status",
                 Ada.Strings.Fixed.Trim
                   (Integer'Image (Status), Ada.Strings.Left))
              & Stabbypossum_Log.Field ("signed", "true"),
            Required_Fields => "source,actor,status,signed");
         return Status;
      end if;

      if not Fresh
        and then Stabbypossum_Storage.Get_Object (Config, Actor, Data)
      then
         if Cached_Actor_Valid (Data) then
            declare
               Baseurl : constant String := To_String (Config.Baseurl);
            begin
               if (Actor'Length < Baseurl'Length
                   or else
                     Actor (Actor'First .. Actor'First + Baseurl'Length - 1)
                     /= Baseurl)
                 and then Stabbypossum_Storage.Object_Age_Seconds
                   (Config, Actor) > 36.0 * 3600.0
               then
                  declare
                     Ignored : constant Boolean :=
                       Stabbypossum_Storage.Enqueue_Actor_Refresh (User, Actor);
                  begin
                     null;
                  end;
               end if;
            end;
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.actor",
               Event   => "request",
               Reason  => "cache-hit",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1805,
               Site    => "xulf-0374cc21-c66f-4ee5-8cb0-eb138c451656",
               Extra   =>
                 Stabbypossum_Log.Field ("source", "cache")
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("status", "200")
                 & Stabbypossum_Log.Field ("signed", "true"),
               Required_Fields => "source,actor,status,signed");
            return 200;
         else
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.actor",
               Event   => "cache-reject",
               Reason  => "corrupt-actor-object",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1819,
               Site    => "xulf-99f7fd4c-bd24-4492-91fc-54df6b4f0c31",
               Extra   =>
                 Stabbypossum_Log.Field ("source", "cache")
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("signed", "true")
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "source,actor,signed,retry");
            Data := Stabbypossum_JSON.Create_Null;
         end if;
      end if;

      --  An actor's document is what every ActivityPub server answers:
      --  whether it did counts for its domain.
      Status := ActivityPub_Request (Config, User, Actor, Data, Garbage);
      Stabbypossum_Protocol_Health.Note_Fetch (Actor, Status, Garbage);
      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.actor",
         Event   => "request",
         Reason  => "network-fetch",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 1836,
         Site    => "xulf-3018f408-4f37-4da3-ab79-8f3044313ec4",
         Extra   =>
           Stabbypossum_Log.Field ("source", "network")
           & Stabbypossum_Log.Field ("actor", Actor)
           & Stabbypossum_Log.Field
             ("status",
              Ada.Strings.Fixed.Trim
                (Integer'Image (Status), Ada.Strings.Left))
           & Stabbypossum_Log.Field ("signed", "true"),
         Required_Fields => "source,actor,status,signed");

      if Valid_Status (Status) then
         if Counts then
            Data := Actor_Get_Collections (Config, User, Data);
         else
            Carried := Carry_Counts (Config, Actor, Data);
         end if;

         if not Stabbypossum_Storage.Overwrite_Object (Config, Actor, Data) then
            Stabbypossum_Log.Error_XULF
              (Context => "s2s.actor",
               Event   => "cache-write-failed",
               Reason  => "object-store",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1943,
               Extra   =>
                 Stabbypossum_Log.Field ("source", "network")
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("signed", "true")
                 & Stabbypossum_Log.Field ("retry", "false"));
            return 500;
         end if;
         if not Counts and then not Carried then
            Queue_Counts (Config, Actor);
         end if;
      end if;

      return Status;
   end Actor_Request;

   function Actor_Request_Unsigned
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String;
      Data   : out Stabbypossum_JSON.Value;
      Fresh  : Boolean := False;
      Counts : Boolean := True) return Integer
   is
      Carried : Boolean := False;
      Result : HTTP_Result;
      Status : Integer;
   begin
      Data := Stabbypossum_JSON.Create_Null;

      Status := Local_Actor_Request (Config, Actor, Data);
      if Status /= 0 then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor",
            Event   => "request",
            Reason  => "local-actor",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1895,
            Site    => "xulf-e3bd28bd-b5f6-4dac-9d1e-38878d24b2ed",
            Extra   =>
              Stabbypossum_Log.Field ("source", "local")
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field
                ("status",
                 Ada.Strings.Fixed.Trim
                   (Integer'Image (Status), Ada.Strings.Left))
              & Stabbypossum_Log.Field ("signed", "false"),
            Required_Fields => "source,actor,status,signed");
         return Status;
      end if;

      if not Fresh
        and then Stabbypossum_Storage.Get_Object (Config, Actor, Data)
      then
         if Cached_Actor_Valid (Data) then
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.actor",
               Event   => "request",
               Reason  => "cache-hit",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1915,
               Site    => "xulf-2694619c-949a-44f2-8b72-6649596d60c9",
               Extra   =>
                 Stabbypossum_Log.Field ("source", "cache")
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("status", "200")
                 & Stabbypossum_Log.Field ("signed", "false"),
               Required_Fields => "source,actor,status,signed");
            return 200;
         end if;

         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor",
            Event   => "cache-reject",
            Reason  => "corrupt-actor-object",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 1930,
            Site    => "xulf-9b288c40-8f3f-4e68-b88c-a12968226611",
            Extra   =>
              Stabbypossum_Log.Field ("source", "cache")
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("signed", "false")
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "source,actor,signed,retry");
         Data := Stabbypossum_JSON.Create_Null;
      end if;

      Result := Unsigned_GET (Actor);
      Status := Result.Status;
      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.actor",
         Event   => "request",
         Reason  => "network-fetch",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 1947,
         Site    => "xulf-924eb713-3021-4ca8-b570-82dde4d52bd1",
         Extra   =>
           Stabbypossum_Log.Field ("source", "network")
           & Stabbypossum_Log.Field ("actor", Actor)
           & Stabbypossum_Log.Field
             ("status",
              Ada.Strings.Fixed.Trim
                (Integer'Image (Status), Ada.Strings.Left))
           & Stabbypossum_Log.Field
             ("content-type", To_String (Result.Content_Type))
           & Stabbypossum_Log.Field
             ("payload-bytes", Integer (Length (Result.Payload)))
           & Stabbypossum_Log.Field ("signed", "false"),
         Required_Fields =>
           "source,actor,status,content-type,payload-bytes,signed");

      if Valid_Status (Status) then
         if To_String (Result.Content_Type) = ""
           or else To_String (Result.Payload) = ""
         then
            Stabbypossum_Log.Info_XULF
              (Context => "s2s.actor",
               Event   => "reject",
               Reason  => "empty-response",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1972,
               Site    => "xulf-959b4654-1867-4e89-b593-f00763755657",
               Extra   =>
                 Stabbypossum_Log.Field ("source", "network")
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field
                   ("content-type", To_String (Result.Content_Type))
                 & Stabbypossum_Log.Field
                   ("payload-bytes", Integer (Length (Result.Payload)))
                 & Stabbypossum_Log.Field ("signed", "false")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "source,actor,content-type,payload-bytes,signed,retry");
            return 400;
         end if;

         if not Stabbypossum_HTTP_In_Helpers.Is_Activity_JSON_Content_Type
           (To_String (Result.Content_Type))
         then
            Stabbypossum_Log.Info_XULF
              (Context => "s2s.actor",
               Event   => "reject",
               Reason  => "unsupported-content-type",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 1993,
               Site    => "xulf-777a8638-6bf7-4d11-940a-3e9cef3ac6e9",
               Extra   =>
                 Stabbypossum_Log.Field ("source", "network")
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field
                   ("content-type", To_String (Result.Content_Type))
                 & Stabbypossum_Log.Field
                   ("payload-bytes", Integer (Length (Result.Payload)))
                 & Stabbypossum_Log.Field ("signed", "false")
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "source,actor,content-type,payload-bytes,signed,retry");
            return 500;
         end if;

         Data := Read (To_String (Result.Payload));
         if Counts then
            Data := Actor_Get_Collections_Unsigned (Config, Data);
         else
            Carried := Carry_Counts (Config, Actor, Data);
         end if;

         if not Stabbypossum_Storage.Overwrite_Object (Config, Actor, Data) then
            Stabbypossum_Log.Error_XULF
              (Context => "s2s.actor",
               Event   => "cache-write-failed",
               Reason  => "object-store",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 2110,
               Extra   =>
                 Stabbypossum_Log.Field ("source", "network")
                 & Stabbypossum_Log.Field ("actor", Actor)
                 & Stabbypossum_Log.Field ("signed", "false")
                 & Stabbypossum_Log.Field ("retry", "false"));
            return 500;
         end if;
         if not Counts and then not Carried then
            Queue_Counts (Config, Actor);
         end if;
      end if;

      return Status;
   exception
      when Error : others =>
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor",
            Event   => "failed",
            Reason  => "exception",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2043,
            Site    => "xulf-95d9e34a-c76a-445b-85a1-168f3e040759",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Stabbypossum_Log.Field ("signed", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "actor,error,signed,retry");
         Data := Stabbypossum_JSON.Create_Null;
         return 400;
   end Actor_Request_Unsigned;

   function Actor_Key_Request
     (Config        : Stabbypossum_Server_Config.Server_Config;
      Preferred_UID : String;
      Actor         : String;
      Data          : out Stabbypossum_JSON.Value;
      Fresh         : Boolean := False) return Integer
   is
      Unsigned_Status : constant Integer :=
        Actor_Request_Unsigned (Config, Actor, Data, Fresh, Counts => False);
      Signer : Stabbypossum_Storage.User;
      Signer_UID : Unbounded_String := To_Unbounded_String (Preferred_UID);
      Signer_Available : Boolean := False;
      Signed_Status : Integer := Unsigned_Status;
   begin
      if not Stabbypossum_Inbound_Signature_Helpers
        .Authorized_Fetch_Fallback_Allowed (Unsigned_Status)
      then
         return Unsigned_Status;
      end if;

      --  The key is asked for on nobody's behalf: the Application signs,
      --  and an account only when it cannot.
      Signer_Available :=
        Stabbypossum_Actor.Application_Signer (Config, Signer)
        and then Secret_Key (Config, Signer) /= "";

      if not Signer_Available and then Signer_UID /= Null_Unbounded_String then
         Signer_Available :=
           Stabbypossum_Storage.Open_User
             (Config, To_String (Signer_UID), Signer);
         if Signer_Available then
            Signer_Available := Secret_Key (Config, Signer) /= "";
         end if;
      end if;

      if not Signer_Available then
         Signer_UID := Config.Admin_Account;
         if Signer_UID /= Null_Unbounded_String then
            Signer_Available :=
              Stabbypossum_Storage.Open_User
                (Config, To_String (Signer_UID), Signer);
            if Signer_Available then
               Signer_Available := Secret_Key (Config, Signer) /= "";
            end if;
         end if;
      end if;

      if not Signer_Available then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature.actor-key",
            Event   => "fallback-unavailable",
            Reason  => "no-local-signing-actor",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2350,
            Site    => "xulf-20463c57-6ec8-4dc6-acd8-4884448a86cf",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("unsigned-status", Unsigned_Status)
              & Stabbypossum_Log.Field
                  ("preferred-uid",
                   (if Preferred_UID = "" then "n/a" else Preferred_UID))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "actor,unsigned-status,preferred-uid,retry");
         return Unsigned_Status;
      end if;

      Signed_Status :=
        Actor_Request (Config, Signer, Actor, Data, Fresh, Counts => False);
      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.signature.actor-key",
         Event   =>
           (if Valid_Status (Signed_Status)
            then "fallback-accepted" else "fallback-rejected"),
         Reason  =>
           (if Valid_Status (Signed_Status)
            then "authorized-fetch-succeeded"
            else "authorized-fetch-failed"),
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 2390,
         Site    => "xulf-94bad2ad-69b1-4804-a7d5-ffbdc86b2987",
         Extra   =>
           Stabbypossum_Log.Field ("actor", Actor)
           & Stabbypossum_Log.Field ("signer-uid", To_String (Signer_UID))
           & Stabbypossum_Log.Field ("unsigned-status", Unsigned_Status)
           & Stabbypossum_Log.Field ("signed-status", Signed_Status)
           & Stabbypossum_Log.Field
               ("retry",
                Boolean'Image
                  (Stabbypossum_Inbound_Signature_Helpers
                     .Classify_Actor_Key_Fetch (Signed_Status) =
                   Stabbypossum_Inbound_Signature_Helpers.Actor_Key_Transient)),
         Required_Fields =>
           "actor,signer-uid,unsigned-status,signed-status,retry");
      return Signed_Status;
   end Actor_Key_Request;

   function Get_Actor_Inbox
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Shared : Boolean := True) return String
   is
      Data   : Stabbypossum_JSON.Value;
      Status : constant Integer := Actor_Request (Config, User, Actor, Data);
   begin
      if not Valid_Status (Status)
        or else Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor_inbox",
            Event   => "unavailable",
            Reason  => "actor-request-failed",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2094,
            Site    => "xulf-2a574e76-3896-4be2-b45d-9254bfbe27e9",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("status", Status)
              & Stabbypossum_Log.Field
                ("shared-requested", Boolean'Image (Shared))
              & Stabbypossum_Log.Field ("inbox", "n/a")
              & Stabbypossum_Log.Field ("shared-used", "n/a"),
            Required_Fields =>
              "actor,status,shared-requested,inbox,shared-used");
         return "";
      end if;

      if Shared
        and then Stabbypossum_JSON.Has_Field (Data, "endpoints")
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "endpoints"))
          = Stabbypossum_JSON.Object_Value
      then
         declare
            Endpoints : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Data, "endpoints");
         begin
            if Stabbypossum_JSON.Has_Field (Endpoints, "sharedInbox")
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Endpoints, "sharedInbox")) =
                Stabbypossum_JSON.String_Value
            then
               Stabbypossum_Log.Debug_XULF
                 (Context => "s2s.actor_inbox",
                  Event   => "resolved",
                  Reason  => "shared-inbox",
                  File    => "src/activitypub/stabbypossum_s2s_http.adb",
                  Line    => 2113,
                  Site    => "xulf-9a447cda-cae6-412a-ac7c-9f1cdbb5ff1c",
                  Extra   =>
                    Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("status", Status)
                    & Stabbypossum_Log.Field
                      ("shared-requested", Boolean'Image (Shared))
                    & Stabbypossum_Log.Field
                      ("inbox", String'(Stabbypossum_JSON.Get (Endpoints, "sharedInbox")))
                    & Stabbypossum_Log.Field ("shared-used", "TRUE"),
                  Required_Fields =>
                    "actor,status,shared-requested,inbox,shared-used");
               return String'(Stabbypossum_JSON.Get (Endpoints, "sharedInbox"));
            end if;
         end;
      end if;

      if Stabbypossum_JSON.Has_Field (Data, "inbox")
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Data, "inbox"))
          = Stabbypossum_JSON.String_Value
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.actor_inbox",
            Event   => "resolved",
            Reason  => "direct-inbox",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2127,
            Site    => "xulf-0256ea9e-4cc0-46b5-9335-66a719bbaae8",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("status", Status)
              & Stabbypossum_Log.Field
                ("shared-requested", Boolean'Image (Shared))
              & Stabbypossum_Log.Field ("inbox", String'(Stabbypossum_JSON.Get (Data, "inbox")))
              & Stabbypossum_Log.Field ("shared-used", "FALSE"),
            Required_Fields =>
              "actor,status,shared-requested,inbox,shared-used");
         return String'(Stabbypossum_JSON.Get (Data, "inbox"));
      end if;

      return "";
   end Get_Actor_Inbox;

   function Signature_Value
     (Signature_Header : String;
      Name             : String) return String
   is
      use Stabbypossum_HTTP_Signature_Boundary;
      Parsed : Legacy_Signature_Parameters;
      Status : Legacy_Parse_Status;
   begin
      Parse_Legacy (Signature_Header, Parsed, Status);
      if Status /= Legacy_Parse_OK then
         return "";
      elsif Name = "keyId" then
         return To_String (Parsed.Key_ID);
      elsif Name = "algorithm" then
         return To_String (Parsed.Algorithm);
      elsif Name = "headers" then
         return To_String (Parsed.Headers);
      elsif Name = "signature" then
         return To_String (Parsed.Signature);
      elsif Name = "created" then
         return To_String (Parsed.Created);
      elsif Name = "expires" then
         return To_String (Parsed.Expires);
      else
         return "";
      end if;
   end Signature_Value;

   function Legacy_Authorization_Header
     (Authorization : String;
      Found         : out Boolean;
      Valid         : out Boolean) return String
   is
      use Stabbypossum_HTTP_Signature_Boundary;
      Parsed : Legacy_Signature_Parameters;
      Status : Legacy_Parse_Status;
      First : Natural := Authorization'First;
   begin
      Parse_Legacy_Authorization
        (Authorization, Parsed, Found, Status);
      Valid := not Found or else Status = Legacy_Parse_OK;
      if not Found or else not Valid then
         return "";
      end if;

      while First <= Authorization'Last
        and then Authorization (First) in ' ' | ASCII.HT
      loop
         First := First + 1;
      end loop;
      First := First + 9;
      while First <= Authorization'Last
        and then Authorization (First) in ' ' | ASCII.HT
      loop
         First := First + 1;
      end loop;
      return Authorization (First .. Authorization'Last);
   end Legacy_Authorization_Header;

   function Strip_Key_Fragment (Key_ID : String) return String is
   begin
      return Stabbypossum_URL_Helpers.Strip_Key_Fragment (Key_ID);
   end Strip_Key_Fragment;

   function Request_Header_Value
     (Request : Stabbypossum_JSON.Value;
      Name    : String) return String
   is
      Lower_Name : constant String :=
        Ada.Characters.Handling.To_Lower (Name);
      Header_Map : constant Stabbypossum_JSON.Value :=
        Object_Field (Request, "headers");
   begin
      if Stabbypossum_JSON.Kind (Header_Map) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (Header_Map, Lower_Name)
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Header_Map, Lower_Name)) =
          Stabbypossum_JSON.String_Value
      then
         return Ada.Strings.Fixed.Trim
           (String'(Stabbypossum_JSON.Get (Header_Map, Lower_Name)), Ada.Strings.Both);
      end if;

      return Ada.Strings.Fixed.Trim
        (String_Field (Request, Lower_Name), Ada.Strings.Both);
   end Request_Header_Value;

   function Request_Header_Present
     (Request : Stabbypossum_JSON.Value;
      Name    : String) return Boolean
   is
      Lower_Name : constant String :=
        Ada.Characters.Handling.To_Lower (Name);
      Header_Map : constant Stabbypossum_JSON.Value :=
        Object_Field (Request, "headers");
   begin
      return
        (Stabbypossum_JSON.Kind (Header_Map) = Stabbypossum_JSON.Object_Value
         and then Stabbypossum_JSON.Has_Field (Header_Map, Lower_Name)
         and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Header_Map, Lower_Name)) =
           Stabbypossum_JSON.String_Value)
        or else
          (Stabbypossum_JSON.Kind (Request) = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Has_Field (Request, Lower_Name)
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Request, Lower_Name)) =
             Stabbypossum_JSON.String_Value);
   end Request_Header_Present;

   function Normalize_Authority
     (Scheme    : String;
      Authority : String) return String
   is
      Lower : constant String := Ada.Characters.Handling.To_Lower
        (Ada.Strings.Fixed.Trim (Authority, Ada.Strings.Both));
   begin
      if Scheme = "https" and then Lower'Length > 4
        and then Lower (Lower'Last - 3 .. Lower'Last) = ":443"
      then
         return Lower (Lower'First .. Lower'Last - 4);
      elsif Scheme = "http" and then Lower'Length > 3
        and then Lower (Lower'Last - 2 .. Lower'Last) = ":80"
      then
         return Lower (Lower'First .. Lower'Last - 3);
      end if;
      return Lower;
   end Normalize_Authority;

   function Hex_Value (Ch : Character; OK : out Boolean) return Natural is
   begin
      OK := True;
      if Ch in '0' .. '9' then
         return Character'Pos (Ch) - Character'Pos ('0');
      elsif Ch in 'A' .. 'F' then
         return Character'Pos (Ch) - Character'Pos ('A') + 10;
      elsif Ch in 'a' .. 'f' then
         return Character'Pos (Ch) - Character'Pos ('a') + 10;
      end if;
      OK := False;
      return 0;
   end Hex_Value;

   function Form_Canonical (Value : String; OK : out Boolean) return String is
      Bytes : Unbounded_String;
      Result : Unbounded_String;
      Index : Natural := Value'First;
      Hex : constant String := "0123456789ABCDEF";
   begin
      OK := True;
      while Index <= Value'Last loop
         if Value (Index) = '+' then
            Append (Bytes, ' ');
            Index := Index + 1;
         elsif Value (Index) = '%' then
            if Index + 2 > Value'Last then
               OK := False;
               return "";
            end if;
            declare
               High_OK, Low_OK : Boolean;
               High : constant Natural := Hex_Value (Value (Index + 1), High_OK);
               Low : constant Natural := Hex_Value (Value (Index + 2), Low_OK);
            begin
               if not High_OK or else not Low_OK then
                  OK := False;
                  return "";
               end if;
               Append (Bytes, Character'Val (High * 16 + Low));
            end;
            Index := Index + 3;
         else
            Append (Bytes, Value (Index));
            Index := Index + 1;
         end if;
      end loop;

      for Ch of To_String (Bytes) loop
         if Ch in 'A' .. 'Z' or else Ch in 'a' .. 'z'
           or else Ch in '0' .. '9' or else Ch in '*' | '-' | '.' | '_'
         then
            Append (Result, Ch);
         elsif Ch = ' ' then
            Append (Result, "%20");
         else
            declare
               Code : constant Natural := Character'Pos (Ch);
            begin
               Append (Result, '%');
               Append (Result, Hex (Hex'First + Code / 16));
               Append (Result, Hex (Hex'First + Code mod 16));
            end;
         end if;
      end loop;
      return To_String (Result);
   end Form_Canonical;

   function Query_Parameter_Value
     (Query : String;
      Name  : String;
      Found : out Boolean) return String
   is
      Index : Natural := Query'First;
      Result : Unbounded_String;
      Count : Natural := 0;
   begin
      Found := False;
      while Index <= Query'Last loop
         declare
            Amp : constant Natural := Ada.Strings.Fixed.Index
              (Query (Index .. Query'Last), "&");
            Last : constant Natural :=
              (if Amp = 0 then Query'Last else Amp - 1);
            Equals : constant Natural := Ada.Strings.Fixed.Index
              (Query (Index .. Last), "=");
            Raw_Name : constant String :=
              (if Equals = 0 then Query (Index .. Last)
               else Query (Index .. Equals - 1));
            Raw_Value : constant String :=
              (if Equals = 0 or else Equals = Last then ""
               else Query (Equals + 1 .. Last));
            Name_OK, Value_OK : Boolean;
            Canonical_Name : constant String :=
              Form_Canonical (Raw_Name, Name_OK);
            Canonical_Value : constant String :=
              Form_Canonical (Raw_Value, Value_OK);
         begin
            if not Name_OK or else not Value_OK then
               return "";
            elsif Canonical_Name = Name then
               Count := Count + 1;
               Result := To_Unbounded_String (Canonical_Value);
            end if;
            exit when Amp = 0;
            Index := Amp + 1;
         end;
      end loop;
      Found := Count = 1;
      return (if Found then To_String (Result) else "");
   end Query_Parameter_Value;

   function Modern_Component_Value
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Request   : Stabbypossum_JSON.Value;
      Component : Stabbypossum_HTTP_Structured_Signatures.Component_Descriptor;
      Found     : out Boolean) return String
   is
      Name : constant String := To_String (Component.Name);
      Scheme : constant String := Ada.Characters.Handling.To_Lower
        (To_String (Config.Protocol));
      Authority : constant String := Normalize_Authority
        (Scheme, Request_Header_Value (Request, "host"));
      Target : constant String := String_Field
        (Request, "request-target",
         String_Field (Request, "uri", String_Field (Request, "path")));
      Path : constant String := String_Field (Request, "path", "/");
      Query : constant String := String_Field (Request, "query");
   begin
      Found := True;
      if Name = "@method" then
         return String_Field (Request, "method");
      elsif Name = "@target-uri" then
         Found := Authority /= "" and then Target /= "";
         return Scheme & "://" & Authority & Target;
      elsif Name = "@authority" then
         Found := Authority /= "";
         return Authority;
      elsif Name = "@scheme" then
         Found := Scheme = "http" or else Scheme = "https";
         return Scheme;
      elsif Name = "@request-target" then
         Found := Target /= "";
         return Target;
      elsif Name = "@path" then
         return (if Path = "" then "/" else Path);
      elsif Name = "@query" then
         return "?" & Query;
      elsif Name = "@query-param" then
         return Query_Parameter_Value
           (Query, To_String (Component.Query_Name), Found);
      end if;

      Found := Request_Header_Present (Request, Name);
      return Request_Header_Value (Request, Name);
   end Modern_Component_Value;

   function Modern_Signature_Base
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Request   : Stabbypossum_JSON.Value;
      Candidate : Stabbypossum_HTTP_Structured_Signatures.Signature_Input_Member;
      Error     : out Stabbypossum_Storage.Text) return String
   is
      Result : Unbounded_String;
   begin
      Error := Null_Unbounded_String;
      for Component of Candidate.Components loop
         declare
            Found : Boolean;
            Name : constant String := To_String (Component.Name);
            Value : constant String := Modern_Component_Value
              (Config, Request, Component, Found);
         begin
            if not Found then
               Error := To_Unbounded_String
                 ("cannot derive RFC 9421 component '" & Name & "'");
               return "";
            elsif Ada.Strings.Fixed.Index (Value, String'(1 => ASCII.LF)) /= 0
              or else Ada.Strings.Fixed.Index
                (Value, String'(1 => ASCII.CR)) /= 0
              or else Stabbypossum_String_Helpers.Has_Non_ASCII (Value)
            then
               Error := To_Unbounded_String
                 ("RFC 9421 component is not printable ASCII: " & Name);
               return "";
            end if;
            if Length (Result) /= 0 then
               Append (Result, ASCII.LF);
            end if;
            Append
              (Result,
               To_String (Component.Serialized) & ": " & Value);
         end;
      end loop;
      if Length (Result) /= 0 then
         Append (Result, ASCII.LF);
      end if;
      Append
        (Result,
         """@signature-params"": " & To_String (Candidate.Parameters));
      return To_String (Result);
   end Modern_Signature_Base;

   function Modern_Component_Names
     (Candidate :
        Stabbypossum_HTTP_Structured_Signatures.Signature_Input_Member)
      return String
   is
      Result : Unbounded_String;
   begin
      for Component of Candidate.Components loop
         if Length (Result) /= 0 then
            Append (Result, ',');
         end if;
         Append (Result, To_String (Component.Name));
      end loop;
      return To_String (Result);
   end Modern_Component_Names;

   function Structured_String (Value : String) return String is
      Result : Unbounded_String;
   begin
      Append (Result, '"');
      for Ch of Value loop
         if Character'Pos (Ch) not in 16#20# .. 16#7E# then
            raise Constraint_Error with
              "RFC 8941 strings must contain printable ASCII";
         end if;
         if Ch in '"' | '\' then
            Append (Result, '\');
         end if;
         Append (Result, Ch);
      end loop;
      Append (Result, '"');
      return To_String (Result);
   end Structured_String;

   function Sign_Payload_RFC9421
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Method : String;
      URL    : String;
      Payload : String := "";
      Sync    : String := "") return Stabbypossum_JSON.Value
   is
      Host, Target : Unbounded_String;
      Hash : constant GNAT.SHA256.Binary_Message_Digest :=
        GNAT.SHA256.Digest (Payload);
      Hash_B64 : constant String := Stabbypossum_Base64.Encode (Hash);
      Digest : constant String := "sha-256=:" & Hash_B64 & ":";
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (Year => 1970, Month => 1, Day => 1,
           Hour => 0, Minute => 0, Second => 0, Time_Zone => 0);
      Created : constant String := Ada.Strings.Fixed.Trim
        (Long_Long_Integer'Image
           (Long_Long_Integer (Ada.Calendar.Clock - Epoch)),
         Ada.Strings.Both);
      Key_ID : constant String := To_String (User.Actor) & "#main-key";
      Signature_Params : constant String :=
        "(""@method"" ""@authority"" ""@path"" ""content-digest"""
        & (if Sync = "" then "" else " """ & Sync_Header & """")
        & ")"
        & ";created=" & Created
        & ";keyid=" & Structured_String (Key_ID)
        & ";alg=" & Structured_String ("rsa-v1_5-sha256");
      Result : Stabbypossum_JSON.Value := Create_Object;
      Authority, Request_Target, Path : Unbounded_String;
      Base, Signature : Unbounded_String;
      Question : Natural;
      Scheme : constant String := Ada.Characters.Handling.To_Lower
        (To_String (Config.Protocol));
   begin
      URL_Parts (URL, Host, Target);
      Authority := To_Unbounded_String
        (Normalize_Authority (Scheme, To_String (Host)));
      Request_Target := To_Unbounded_String ("/" & To_String (Target));
      Question := Ada.Strings.Fixed.Index (To_String (Request_Target), "?");
      Path := To_Unbounded_String
        ((if Question = 0 then To_String (Request_Target)
          elsif Question = 1 then "/"
          else To_String (Request_Target)
            (To_String (Request_Target)'First .. Question - 1)));
      Base := To_Unbounded_String
        ("""@method"": " & Method & ASCII.LF
         & """@authority"": " & To_String (Authority) & ASCII.LF
         & """@path"": " & To_String (Path) & ASCII.LF
         & """content-digest"": " & Digest & ASCII.LF
         & (if Sync = "" then ""
            else """" & Sync_Header & """: " & Sync & ASCII.LF)
         & """@signature-params"": " & Signature_Params);
      Signature := To_Unbounded_String
        (Sign_RSA_SHA256 (Secret_Key (Config, User), To_String (Base)));

      Stabbypossum_JSON.Set_Field (Result, "date", Stabbypossum_HTTP_Date_Helpers.HTTP_Date);
      Stabbypossum_JSON.Set_Field (Result, "content-digest", Digest);
      if Sync /= "" then
         Stabbypossum_JSON.Set_Field (Result, Sync_Header, Sync);
      end if;
      Stabbypossum_JSON.Set_Field (Result, "signature-input", "sig1=" & Signature_Params);
      Stabbypossum_JSON.Set_Field (Result, "signature", "sig1=:" & To_String (Signature) & ":");
      Stabbypossum_JSON.Set_Field (Result, "user-agent",
         Stabbypossum_Version.Runtime_Product_Token
         & "; +" & To_String (Config.Baseurl) & "/");
      if Method = "POST" then
         Result := Stabbypossum_JSON.With_Field (Result, "content-type", Stabbypossum_JSON.Create
           ("application/activity+json"));
      else
         Result := Stabbypossum_JSON.With_Field (Result, "accept", Stabbypossum_JSON.Create
           ("application/activity+json"));
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.sign_payload",
         Event   => "signed",
         Reason  => "outbound-payload-signed",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 2847,
         Site    => "xulf-f4820399-64d6-48c2-b6a4-17006233ee94",
         Extra   =>
           Stabbypossum_Log.Field ("profile", "rfc9421")
           & Stabbypossum_Log.Field ("method", Method)
           & Stabbypossum_Log.Field
             ("request-target", To_String (Request_Target))
           & Stabbypossum_Log.Field ("host", To_String (Authority))
           & Stabbypossum_Log.Field ("algorithm", "rsa-v1_5-sha256")
           & Stabbypossum_Log.Field ("signature-keyid", Key_ID)
           & Stabbypossum_Log.Field ("signature-bytes", Length (Signature))
           & Stabbypossum_Log.Field ("payload-bytes", Payload'Length)
           & Stabbypossum_Log.Field ("private-key-sent", "false"),
         Required_Fields =>
           "profile,method,request-target,host,algorithm,signature-keyid,"
           & "signature-bytes,payload-bytes,private-key-sent");
      return Result;
   end Sign_Payload_RFC9421;

   function Header_Value
     (Request : Stabbypossum_JSON.Value;
      Name    : String;
      Created : String;
      Expires : String) return String
   is
      Lower_Name : constant String :=
        Ada.Characters.Handling.To_Lower (Name);
      Method : constant String :=
        Stabbypossum_URL_Helpers.Method_Lower (String_Field (Request, "method"));
      Target : constant String :=
        String_Field
          (Request,
           "request-target",
           String_Field (Request, "uri", String_Field (Request, "path")));
   begin
      if Lower_Name = "(request-target)" then
         return Method & " " & Target;
      elsif Lower_Name = "(created)" then
         return Created;
      elsif Lower_Name = "(expires)" then
         return Expires;
      end if;

      return Request_Header_Value (Request, Lower_Name);
   end Header_Value;

   function Signature_String
     (Request : Stabbypossum_JSON.Value;
      Headers : String;
      Created : String;
      Expires : String;
      Error   : out Stabbypossum_Storage.Text) return String
   is
      Start : Positive := Headers'First;
      Space : Natural;
      Result : Unbounded_String;
   begin
      Error := Null_Unbounded_String;

      while Start <= Headers'Last loop
         while Start <= Headers'Last and then Headers (Start) = ' ' loop
            Start := Start + 1;
         end loop;

         exit when Start > Headers'Last;

         Space := Ada.Strings.Fixed.Index (Headers (Start .. Headers'Last), " ");

         declare
            Name : constant String := Ada.Characters.Handling.To_Lower
              (if Space = 0
               then Headers (Start .. Headers'Last)
               else Headers (Start .. Space - 1));
            Value : constant String :=
              Header_Value (Request, Name, Created, Expires);
            Present : constant Boolean :=
              (if Name in "(request-target)" | "(created)" | "(expires)"
               then Value /= ""
               else Request_Header_Present (Request, Name));
         begin
            if not Present then
               Error := To_Unbounded_String
                 ("cannot find header '" & Name & "'");
               return "";
            end if;

            if Ada.Strings.Fixed.Index (Value, String'(1 => ASCII.LF)) /= 0
              or else Ada.Strings.Fixed.Index
                (Value, String'(1 => ASCII.CR)) /= 0
            then
               Error := To_Unbounded_String
                 ("header '" & Name & "' contains a newline");
               return "";
            end if;

            if Length (Result) /= 0 then
               Append (Result, ASCII.LF);
            end if;

            Append (Result, Name & ": " & Value);
         end;

         exit when Space = 0;
         Start := Space + 1;
      end loop;

      return To_String (Result);
   end Signature_String;

   -- Replay/freshness window for an inbound signed Date header, matching
   -- common ActivityPub/Mastodon tolerance. A missing, malformed, or
   -- out-of-window Date is rejected outright rather than accepted with a
   -- best-effort guess.
   Max_Signature_Age : constant Duration := 300.0;

   function Signature_Date_Fresh (Date_Header : String) return Boolean is
      Year, Month, Day, Hour, Minute, Second : Natural;
      Parsed : Boolean;
   begin
      Stabbypossum_HTTP_Date_Format_Helpers.Parse_HTTP_Date
        (Date_Header, Year, Month, Day, Hour, Minute, Second, Parsed);

      if not Parsed then
         return False;
      end if;

      declare
         Signed_Time : constant Ada.Calendar.Time :=
           Ada.Calendar.Formatting.Time_Of
             (Year => Year, Month => Month, Day => Day,
              Hour => Hour, Minute => Minute, Second => Second,
              Time_Zone => 0);
         Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      begin
         return abs (Now - Signed_Time) <= Max_Signature_Age;
      end;
   exception
      when others =>
         return False;
   end Signature_Date_Fresh;

   function Unix_Time_Fresh
     (Created : String;
      Expires : String) return Boolean
   is
      function Decimal_Natural
        (Value : String;
         Valid : out Boolean) return Natural
      is
         Result : Natural := 0;
      begin
         Valid := Value'Length > 0;
         for Index in Value'Range loop
            if Value (Index) not in '0' .. '9'
              or else Result > (Natural'Last - 9) / 10
            then
               Valid := False;
               return 0;
            end if;
            Result := Result * 10
              + Character'Pos (Value (Index)) - Character'Pos ('0');
         end loop;
         return Result;
      end Decimal_Natural;

      Created_OK, Expires_OK : Boolean;
      Created_Seconds : constant Natural :=
        Decimal_Natural (Created, Created_OK);
      Expires_Seconds : constant Natural :=
        (if Expires = "" then 0 else Decimal_Natural (Expires, Expires_OK));
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (Year => 1970, Month => 1, Day => 1,
           Hour => 0, Minute => 0, Second => 0, Time_Zone => 0);
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Created_Time : Ada.Calendar.Time;
   begin
      if not Created_OK then
         return False;
      end if;
      Created_Time := Epoch + Duration (Created_Seconds);
      if abs (Now - Created_Time) > Max_Signature_Age then
         return False;
      end if;
      if Expires /= "" then
         if not Expires_OK or else Expires_Seconds < Created_Seconds then
            return False;
         end if;
         return Now <= Epoch + Duration (Expires_Seconds);
      end if;
      return True;
   exception
      when others =>
         return False;
   end Unix_Time_Fresh;

   procedure Actor_Public_Key_Matching
     (Actor          : Stabbypossum_JSON.Value;
      Requested_ID   : String;
      Public_Key_PEM : out Unbounded_String;
      Declared_ID    : out Unbounded_String;
      Declared_Owner : out Unbounded_String)
   is

      procedure Consider (Candidate : Stabbypossum_JSON.Value) is
         Candidate_ID : constant String := String_Field (Candidate, "id");
         Owner : constant String := String_Field
           (Candidate, "owner", String_Field (Candidate, "controller"));
         PEM : constant String := String_Field (Candidate, "publicKeyPem");
      begin
         if Public_Key_PEM = Null_Unbounded_String
           and then Stabbypossum_JSON.Kind (Candidate) = Stabbypossum_JSON.Object_Value
           and then Candidate_ID = Requested_ID
           and then PEM /= ""
         then
            Public_Key_PEM := To_Unbounded_String (PEM);
            Declared_ID := To_Unbounded_String (Candidate_ID);
            Declared_Owner := To_Unbounded_String (Owner);
         end if;
      end Consider;

      procedure Search_Field (Name : String) is
      begin
         if Stabbypossum_JSON.Kind (Actor) /= Stabbypossum_JSON.Object_Value
           or else not Stabbypossum_JSON.Has_Field
           (Actor, Name)
         then
            return;
         end if;
         declare
            Field : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Actor, Name);
         begin
            if Stabbypossum_JSON.Kind (Field) = Stabbypossum_JSON.Object_Value then
               Consider (Field);
            elsif Stabbypossum_JSON.Kind (Field) = Stabbypossum_JSON.Array_Value then
               declare
                  Items : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Field);
               begin
                  for Index in 1 .. Length (Items) loop
                     Consider (Get (Items, Index));
                  end loop;
               end;
            end if;
         end;
      end Search_Field;
   begin
      Public_Key_PEM := Null_Unbounded_String;
      Declared_ID := Null_Unbounded_String;
      Declared_Owner := Null_Unbounded_String;
      Search_Field ("publicKey");
      Search_Field ("verificationMethod");
   exception
      when others =>
         Public_Key_PEM := Null_Unbounded_String;
         Declared_ID := Null_Unbounded_String;
         Declared_Owner := Null_Unbounded_String;
   end Actor_Public_Key_Matching;

   function Modern_Time_Fresh
     (Candidate :
        Stabbypossum_HTTP_Structured_Signatures.Signature_Input_Member)
      return Boolean
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (Year => 1970, Month => 1, Day => 1,
           Hour => 0, Minute => 0, Second => 0, Time_Zone => 0);
      Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Created_Time : Ada.Calendar.Time;
   begin
      if not Candidate.Has_Created or else Candidate.Created < 0
        or else Candidate.Created > Long_Long_Integer (Natural'Last)
      then
         return False;
      end if;
      Created_Time := Epoch + Duration (Candidate.Created);
      if abs (Now - Created_Time) > Max_Signature_Age then
         return False;
      elsif Candidate.Has_Expires then
         return Candidate.Expires >= Candidate.Created
           and then Candidate.Expires >= 0
           and then Candidate.Expires <= Long_Long_Integer (Natural'Last)
           and then Now <= Epoch + Duration (Candidate.Expires);
      end if;
      return True;
   exception
      when others =>
         return False;
   end Modern_Time_Fresh;

   function Modern_Content_Digest_Matches
     (Request : Stabbypossum_JSON.Value) return Boolean
   is
      use Stabbypossum_HTTP_Structured_Signatures;
      Values : Signature_Value_Vectors.Vector;
      Status : Structured_Parse_Status;
   begin
      Parse_Signature
        (Request_Header_Value (Request, "content-digest"), Values, Status);
      return Status = Structured_Parse_OK
        and then Signature_For (Values, "sha-256") /= ""
        and then Signature_For (Values, "sha-256") =
          String_Field (Request, "payload-sha256");
   end Modern_Content_Digest_Matches;

   function Verify_Modern_Signature
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Request : Stabbypossum_JSON.Value;
      Key_ID  : out Stabbypossum_Storage.Text;
      Error   : out Stabbypossum_Storage.Text;
      Require_Fresh : Boolean;
      Fetch_UID : String) return Signature_Verification_Result
   is
      use Stabbypossum_HTTP_Structured_Signatures;
      Inputs : Signature_Input_Vectors.Vector;
      Values : Signature_Value_Vectors.Vector;
      Input_Status, Value_Status : Structured_Parse_Status;
      Selected : Signature_Input_Member;
      Selected_Signature : Unbounded_String;
      Supported_Count : Natural := 0;
      Actor : Stabbypossum_JSON.Value;
      Status : Integer;
      Public_Key, Key_Owner, Signed : Unbounded_String;
   begin
      Key_ID := Null_Unbounded_String;
      Error := Null_Unbounded_String;
      Parse_Signature_Input
        (String_Field (Request, "signature-input"), Inputs, Input_Status);
      Parse_Signature
        (String_Field (Request, "signature"), Values, Value_Status);
      if Input_Status /= Structured_Parse_OK
        or else Value_Status /= Structured_Parse_OK
      then
         Error := To_Unbounded_String
           ("malformed RFC 9421 structured fields");
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "check-failed",
            Reason  => "structured-field-parse-failed",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2930,
            Site    => "xulf-1b4644aa-b295-4fae-ac6e-d9ea75bbcfe5",
            Extra   =>
              Stabbypossum_Log.Field ("profile", "rfc9421")
              & Stabbypossum_Log.Field
                ("signature-input-status",
                 Structured_Parse_Status'Image (Input_Status))
              & Stabbypossum_Log.Field
                ("signature-status",
                 Structured_Parse_Status'Image (Value_Status))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "profile,signature-input-status,signature-status,retry");
         return Signature_Invalid;
      end if;

      for Candidate of Inputs loop
         declare
            Signature : constant String :=
              Signature_For (Values, To_String (Candidate.Label));
            Components_OK : Boolean := not Candidate.Components.Is_Empty;
            Has_Method, Has_Authority, Has_Path, Has_Target_URI,
              Has_Digest : Boolean := False;
            Covers_Length : Boolean := False;
         begin
            for Component of Candidate.Components loop
               declare
                  Name : constant String := To_String (Component.Name);
               begin
                  Components_OK := Components_OK
                    and then Stabbypossum_HTTP_Signature_Helpers
                      .Modern_Component_Name_Valid (Name)
                    and then Stabbypossum_HTTP_Signature_Helpers
                      .Modern_Component_Parameters_Supported
                        (Name     => Name,
                         Has_Req  => Component.Has_Req,
                         Req      => Component.Req,
                         Has_Tr   => Component.Has_Tr,
                         Tr       => Component.Tr,
                         Has_SF   => Component.Has_SF,
                         SF       => Component.SF,
                         Has_BS   => Component.Has_BS,
                         BS       => Component.BS,
                         Has_Key  => Component.Has_Key,
                         Has_Name => Component.Has_Name);
                  Has_Method := Has_Method or else Name = "@method";
                  Has_Authority := Has_Authority or else Name = "@authority";
                  Has_Path := Has_Path or else Name = "@path";
                  Has_Target_URI := Has_Target_URI or else Name = "@target-uri";
                  Has_Digest := Has_Digest or else Name = "content-digest";
                  Covers_Length := Covers_Length or else Name = "content-length";
               end;
            end loop;

            declare
               Signature_Present : constant Boolean := Signature /= "";
               Key_ID_Present : constant Boolean :=
                 To_String (Candidate.Key_ID) /= "";
               Algorithm_OK : constant Boolean :=
                 Stabbypossum_HTTP_Signature_Helpers
                   .Modern_Algorithm_Supported
                     (To_String (Candidate.Algorithm));
               Fresh_OK : constant Boolean :=
                 not Require_Fresh or else Modern_Time_Fresh (Candidate);
               Digest_OK : constant Boolean :=
                 Modern_Content_Digest_Matches (Request);
               Length_OK : constant Boolean :=
                 not Covers_Length
                 or else Stabbypossum_HTTP_Signature_Helpers
                   .Content_Length_Consistent
                     (Raw_Header => Request_Header_Value
                        (Request, "content-length"),
                      Parsed_Length => Natural_Field
                        (Request, "content-length-value", Natural'Last),
                      Buffered_Size => Natural_Field
                        (Request, "binary-size", Natural'Last),
                      Payload_Length => Natural_Field
                        (Request, "payload-length", Natural'Last));
               Accepted : constant Boolean :=
                 Signature_Present and then Key_ID_Present
                 and then Algorithm_OK and then Components_OK
                 and then Stabbypossum_HTTP_Signature_Helpers
                   .Modern_Request_Coverage_Valid
                     (Has_Method     => Has_Method,
                      Has_Authority  => Has_Authority,
                      Has_Path       => Has_Path,
                      Has_Target_URI => Has_Target_URI,
                      Has_Digest     => Has_Digest)
                 and then Fresh_OK and then Digest_OK and then Length_OK;
            begin
               Stabbypossum_Log.Debug_XULF
                 (Context => "s2s.signature",
                  Event   => "candidate",
                  Reason  =>
                    (if Accepted then "candidate-accepted"
                     else "candidate-rejected"),
                  File    => "src/activitypub/stabbypossum_s2s_http.adb",
                  Line    => 3266,
                  Site    => "xulf-8d4ac1a2-54ba-4e83-91ce-d617ee724a6a",
                  Extra   =>
                    Stabbypossum_Log.Field ("profile", "rfc9421")
                    & Stabbypossum_Log.Field
                      ("label", To_String (Candidate.Label))
                    & Stabbypossum_Log.Field
                      ("algorithm", To_String (Candidate.Algorithm))
                    & Stabbypossum_Log.Field
                      ("keyid-present", Boolean'Image (Key_ID_Present))
                    & Stabbypossum_Log.Field
                      ("signature-present", Boolean'Image (Signature_Present))
                    & Stabbypossum_Log.Field
                      ("components", Modern_Component_Names (Candidate))
                    & Stabbypossum_Log.Field
                      ("component-count", Integer (Candidate.Components.Length))
                    & Stabbypossum_Log.Field
                      ("components-valid", Boolean'Image (Components_OK))
                    & Stabbypossum_Log.Field
                      ("has-method", Boolean'Image (Has_Method))
                    & Stabbypossum_Log.Field
                      ("has-authority", Boolean'Image (Has_Authority))
                    & Stabbypossum_Log.Field
                      ("has-path", Boolean'Image (Has_Path))
                    & Stabbypossum_Log.Field
                      ("has-target-uri", Boolean'Image (Has_Target_URI))
                    & Stabbypossum_Log.Field
                      ("has-content-digest", Boolean'Image (Has_Digest))
                    & Stabbypossum_Log.Field
                      ("freshness-required", Boolean'Image (Require_Fresh))
                    & Stabbypossum_Log.Field
                      ("freshness-valid", Boolean'Image (Fresh_OK))
                    & Stabbypossum_Log.Field
                      ("content-digest-valid", Boolean'Image (Digest_OK))
                    & Stabbypossum_Log.Field
                      ("content-length-covered", Boolean'Image (Covers_Length))
                    & Stabbypossum_Log.Field
                      ("content-length-valid", Boolean'Image (Length_OK))
                    & Stabbypossum_Log.Field
                      ("accepted", Boolean'Image (Accepted)),
                  Required_Fields =>
                    "profile,label,algorithm,keyid-present,signature-present,"
                    & "components,component-count,components-valid,has-method,"
                    & "has-authority,has-path,has-target-uri,"
                    & "has-content-digest,"
                    & "freshness-required,freshness-valid,"
                    & "content-digest-valid,content-length-covered,"
                    & "content-length-valid,accepted");

               if Accepted then
                  Supported_Count := Supported_Count + 1;
                  Selected := Candidate;
                  Selected_Signature := To_Unbounded_String (Signature);
               end if;
            end;
         end;
      end loop;

      if Supported_Count /= 1 then
         Error := To_Unbounded_String
           ((if Supported_Count = 0
             then "no acceptable RFC 9421 signature"
             else "ambiguous acceptable RFC 9421 signatures"));
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "check-failed",
            Reason  =>
              (if Supported_Count = 0
               then "no-supported-modern-signature"
               else "multiple-supported-modern-signatures"),
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 3031,
            Site    => "xulf-eaf83a04-c50c-42a0-bffd-72e2df35d9e6",
            Extra   =>
              Stabbypossum_Log.Field ("profile", "rfc9421")
              & Stabbypossum_Log.Field
                ("input-members", Integer (Inputs.Length))
              & Stabbypossum_Log.Field
                ("signature-members", Integer (Values.Length))
              & Stabbypossum_Log.Field ("acceptable", Supported_Count)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "profile,input-members,signature-members,acceptable,retry");
         return Signature_Invalid;
      end if;

      declare
         Raw_Key_ID : constant String := To_String (Selected.Key_ID);
         Actor_ID : constant String := Strip_Key_Fragment (Raw_Key_ID);
         Query_Pos : constant Natural := Ada.Strings.Fixed.Index (Actor_ID, "?");
      begin
         Key_ID := To_Unbounded_String (Actor_ID);
         Status := Actor_Key_Request (Config, Fetch_UID, Actor_ID, Actor);
         if not Valid_Status (Status) and then Query_Pos > 0 then
            Status := Actor_Key_Request
              (Config,
               Fetch_UID,
               Actor_ID (Actor_ID'First .. Query_Pos - 1),
               Actor);
         end if;
         if not Valid_Status (Status) then
            declare
               Fetch_Result : constant
                 Stabbypossum_Inbound_Signature_Helpers.Actor_Key_Fetch_Result :=
                   Stabbypossum_Inbound_Signature_Helpers
                     .Classify_Actor_Key_Fetch (Status);
            begin
               Error := To_Unbounded_String
                 ("actor request error " & Actor_ID & " "
                  & Integer'Image (Status));
               Stabbypossum_Log.Debug_XULF
                 (Context => "s2s.signature",
                  Event   => "check-failed",
                  Reason  => "actor-fetch-failed",
                  File    => "src/activitypub/stabbypossum_s2s_http.adb",
                  Line    => 3374,
                  Site    => "xulf-fca50b06-1fa3-455f-884e-6c2cabbe7779",
                  Extra   =>
                    Stabbypossum_Log.Field ("profile", "rfc9421")
                    & Stabbypossum_Log.Field
                      ("label", To_String (Selected.Label))
                    & Stabbypossum_Log.Field ("actor", Actor_ID)
                    & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
                    & Stabbypossum_Log.Field ("status", Status)
                    & Stabbypossum_Log.Field
                      ("retry", Boolean'Image
                         (Fetch_Result = Stabbypossum_Inbound_Signature_Helpers
                            .Actor_Key_Transient)),
                  Required_Fields =>
                    "profile,label,actor,keyid,status,retry");
               return
                 (if Fetch_Result = Stabbypossum_Inbound_Signature_Helpers
                    .Actor_Key_Transient
                  then Signature_Transient else Signature_Invalid);
            end;
         end if;

         declare
            Declared_Key_ID, Declared_Owner : Unbounded_String;
            Document_Actor_ID : constant String := String_Field (Actor, "id");
         begin
            Actor_Public_Key_Matching
              (Actor, Raw_Key_ID, Public_Key,
               Declared_Key_ID, Declared_Owner);
            if Public_Key = Null_Unbounded_String
              or else not Stabbypossum_Inbound_Signature_Helpers
                .Actor_Key_Metadata_Valid
                  (Requested_Key_ID => Raw_Key_ID,
                   Declared_Key_ID  => To_String (Declared_Key_ID),
                   Declared_Owner   => To_String (Declared_Owner),
                   Actor_ID         => Document_Actor_ID)
            then
               Error := To_Unbounded_String
                 ("actor key ownership mismatch for " & Raw_Key_ID);
               Stabbypossum_Log.Debug_XULF
                 (Context => "s2s.signature",
                  Event   => "check-failed",
                  Reason  => "actor-key-ownership-mismatch",
                  File    => "src/activitypub/stabbypossum_s2s_http.adb",
                  Line    => 3424,
                  Site    => "xulf-bae97fda-998d-4ce6-993e-5a4a01a60570",
                  Extra   =>
                    Stabbypossum_Log.Field ("profile", "rfc9421")
                    & Stabbypossum_Log.Field
                      ("label", To_String (Selected.Label))
                    & Stabbypossum_Log.Field ("actor-fetch-url", Actor_ID)
                    & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
                    & Stabbypossum_Log.Field
                      ("declared-keyid", To_String (Declared_Key_ID))
                    & Stabbypossum_Log.Field
                      ("declared-owner", To_String (Declared_Owner))
                    & Stabbypossum_Log.Field
                      ("document-actor", Document_Actor_ID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "profile,label,actor-fetch-url,keyid,declared-keyid,"
                    & "declared-owner,document-actor,retry");
               return Signature_Invalid;
            end if;
            Key_Owner := Declared_Owner;
         end;

         Signed := To_Unbounded_String
           (Modern_Signature_Base (Config, Request, Selected, Error));
         if Error /= Null_Unbounded_String
           or else not Verify_RSA_SHA256
             (To_String (Public_Key), To_String (Signed),
              To_String (Selected_Signature))
         then
            if Error = Null_Unbounded_String then
               Error := To_Unbounded_String
                 ("RFC 9421 RSA verify error " & Actor_ID);
            end if;
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.signature",
               Event   => "check-failed",
               Reason  =>
                 (if Signed = Null_Unbounded_String
                  then "signature-base-generation-failed"
                  else "cryptographic-verification-failed"),
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 3478,
               Site    => "xulf-8948a025-2cef-4f3b-a766-a982415bc125",
               Extra   =>
                 Stabbypossum_Log.Field ("profile", "rfc9421")
                 & Stabbypossum_Log.Field
                   ("label", To_String (Selected.Label))
                 & Stabbypossum_Log.Field ("actor", Actor_ID)
                 & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
                 & Stabbypossum_Log.Field
                   ("components", Modern_Component_Names (Selected))
                 & Stabbypossum_Log.Field
                   ("signature-base-bytes", Length (Signed))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "profile,label,actor,keyid,components,"
                 & "signature-base-bytes,retry");
            return Signature_Invalid;
         end if;

         Key_ID := Key_Owner;
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "ok",
            Reason  => "signature-verified",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 3130,
            Site    => "xulf-0867ce4a-b520-4608-b626-373b8fb439aa",
            Extra   =>
              Stabbypossum_Log.Field ("profile", "rfc9421")
              & Stabbypossum_Log.Field
                ("label", To_String (Selected.Label))
              & Stabbypossum_Log.Field ("algorithm", "rsa-v1_5-sha256")
              & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
              & Stabbypossum_Log.Field ("key-owner", To_String (Key_Owner))
              & Stabbypossum_Log.Field
                ("components", Modern_Component_Names (Selected))
              & Stabbypossum_Log.Field
                ("component-count", Integer (Selected.Components.Length)),
            Required_Fields =>
              "profile,label,algorithm,keyid,key-owner,components,"
              & "component-count");
         return Signature_Verified;
      end;
   exception
      when Failure : others =>
         Error := To_Unbounded_String
           ("modern signature verification exception: "
            & Ada.Exceptions.Exception_Name (Failure));
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "check-failed",
            Reason  => "verification-exception",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 3535,
            Site    => "xulf-f1f02ed7-8db4-4995-b16a-62c5907195b3",
            Extra   =>
              Stabbypossum_Log.Field ("profile", "rfc9421")
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "profile,exception,retry");
         return Signature_Transient;
   end Verify_Modern_Signature;

   function Verify_Signature_Unguarded
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Request : Stabbypossum_JSON.Value;
      Key_ID  : out Stabbypossum_Storage.Text;
      Error   : out Stabbypossum_Storage.Text;
      Require_Fresh : Boolean := True;
      Fetch_UID : String := "";
      Fresh_Key : Boolean := False)
      return Signature_Verification_Result
   is
      use Stabbypossum_HTTP_Signature_Boundary;
      Direct_Sig_Header : constant String := String_Field (Request, "signature");
      Authorization : constant String := String_Field (Request, "authorization");
      Auth_Found : Boolean;
      Auth_Valid : Boolean;
      Auth_Sig_Header : constant String :=
        Legacy_Authorization_Header
          (Authorization, Auth_Found, Auth_Valid);
      Sig_Header : constant String :=
        (if Direct_Sig_Header /= "" then Direct_Sig_Header
         else Auth_Sig_Header);
      Parsed_Signature : Legacy_Signature_Parameters;
      Parse_Status : Legacy_Parse_Status;
      Raw_Key_ID : constant String := Signature_Value (Sig_Header, "keyId");
      Algorithm  : constant String := Signature_Value (Sig_Header, "algorithm");
      Headers    : constant String := Signature_Value (Sig_Header, "headers");
      Signature  : constant String := Signature_Value (Sig_Header, "signature");
      Created    : constant String := Signature_Value (Sig_Header, "created");
      Expires    : constant String := Signature_Value (Sig_Header, "expires");
      Actor_ID   : constant String := Strip_Key_Fragment (Raw_Key_ID);
      Query_Pos  : constant Natural :=
        Ada.Strings.Fixed.Index (Actor_ID, "?");
      Actor      : Stabbypossum_JSON.Value;
      Status     : Integer;
      Signed     : Unbounded_String;
      Public_Key : Unbounded_String;
      Key_Owner  : Unbounded_String;
      Key_Was_Cached : Boolean := False;

      --  A key that came from the cache and does not verify may be one
      --  the peer has since rotated: its actor is fetched once more and
      --  the signature checked again, once, against what it now says.
      function Verify_With_Fresh_Key return Signature_Verification_Result is
      begin
         Stabbypossum_Log.Info_XULF
           (Context => "s2s.signature",
            Event   => "key-refetch",
            Reason  => "cached-key-failed",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 4320,
            Site    => "xulf-6c1d2f8e-4a7b-4e19-9f3c-2b8d5e1a7c40",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor_ID)
              & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
              & Stabbypossum_Log.Field ("error", To_String (Error)),
            Required_Fields => "actor,keyid,error");
         return Verify_Signature_Unguarded
           (Config, Request, Key_ID, Error, Require_Fresh, Fetch_UID,
            Fresh_Key => True);
      end Verify_With_Fresh_Key;
   begin
      Key_ID := To_Unbounded_String (Actor_ID);
      Error := Null_Unbounded_String;

      if String_Field (Request, "signature-input") /= "" then
         if Auth_Found then
            Error := To_Unbounded_String
              ("ambiguous RFC 9421 and Authorization signature");
            return Signature_Invalid;
         end if;
         return Verify_Modern_Signature
           (Config, Request, Key_ID, Error, Require_Fresh, Fetch_UID);
      end if;

      Parse_Legacy (Sig_Header, Parsed_Signature, Parse_Status);

      if Direct_Sig_Header /= "" and then Auth_Found then
         Error := To_Unbounded_String
           ("ambiguous legacy Signature and Authorization signature");
         return Signature_Invalid;
      elsif Auth_Found and then not Auth_Valid then
         Error := To_Unbounded_String ("malformed Authorization signature");
         return Signature_Invalid;
      elsif Sig_Header /= "" and then Parse_Status /= Legacy_Parse_OK then
         Error := To_Unbounded_String
           ("malformed legacy signature: "
            & Legacy_Parse_Status'Image (Parse_Status));
         return Signature_Invalid;
      end if;

      if Sig_Header = "" then
         Error := To_Unbounded_String ("missing 'signature' header");
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "check-failed",
            Reason  => "missing-header",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2294,
            Site    => "xulf-476b9154-e085-4a3c-8b5e-58f7f5955fa6",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor_ID)
              & Stabbypossum_Log.Field ("signature-present", "false")
              & Stabbypossum_Log.Field
                ("signature-bytes", Integer (Sig_Header'Length)),
            Required_Fields => "actor,signature-present,signature-bytes");
         return Signature_Invalid;
      end if;

      if Raw_Key_ID = "" or else Algorithm = ""
        or else Headers = "" or else Signature = ""
      then
         Error := To_Unbounded_String ("bad signature header");
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "check-failed",
            Reason  => "bad-header",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2311,
            Site    => "xulf-e723c2d8-cf14-46e2-b46a-ef55d90738e0",
            Extra =>
              Stabbypossum_Log.Field
                ("keyid", (if Raw_Key_ID = "" then "(missing)" else Raw_Key_ID))
              & Stabbypossum_Log.Field
                ("headers-present", Boolean'Image (Headers /= ""))
              & Stabbypossum_Log.Field
                ("signature-present", Boolean'Image (Signature /= ""))
              & Stabbypossum_Log.Field
                ("signature-bytes", Integer (Signature'Length)),
            Required_Fields =>
              "keyid,headers-present,signature-present,signature-bytes");
         return Signature_Invalid;
      end if;

      if Stabbypossum_HTTP_Signature_Helpers.Parse_Legacy_Algorithm
        (Algorithm) =
          Stabbypossum_HTTP_Signature_Helpers.Legacy_Algorithm_Unsupported
      then
         Error := To_Unbounded_String
           ("unsupported legacy signature algorithm: " & Algorithm);
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "check-failed",
            Reason  => "unsupported-algorithm",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2737,
            Site    => "xulf-50fe1138-7984-43f0-b796-cece69472697",
            Extra   =>
              Stabbypossum_Log.Field ("profile", "draft-cavage-12")
              & Stabbypossum_Log.Field ("algorithm", Algorithm)
              & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "profile,algorithm,keyid,retry");
         return Signature_Invalid;
      end if;

      if not Stabbypossum_HTTP_Signature_Helpers.Legacy_Headers_Include_Required
        (Headers, String_Field (Request, "method"))
      then
         Error := To_Unbounded_String
           ("signature does not cover required headers ("
            & Stabbypossum_HTTP_Signature_Helpers.Signed_Headers & "): "
            & Headers);
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "check-failed",
            Reason  => "missing-required-signed-headers",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2604,
            Site    => "xulf-7f2a4e6c-3b9d-4a11-8e5f-1c6d9b2a7e40",
            Extra   =>
              Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
              & Stabbypossum_Log.Field ("actor", Actor_ID)
              & Stabbypossum_Log.Field ("headers", Headers)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "keyid,actor,headers,retry");
         return Signature_Invalid;
      end if;

      declare
         Padded : constant String := " " & Headers & " ";
         Covers_Created : constant Boolean :=
           Contains_ASCII_Case_Insensitive (Padded, " (created) ");
         Covers_Expires : constant Boolean :=
           Contains_ASCII_Case_Insensitive (Padded, " (expires) ");
         Covers_Length : constant Boolean :=
           Contains_ASCII_Case_Insensitive (Padded, " content-length ");
      begin
         if Covers_Created /= (Created /= "")
           or else Covers_Expires /= (Expires /= "")
           or else (Covers_Expires and then not Covers_Created)
           or else
             (Covers_Created
              and then Require_Fresh
              and then not Unix_Time_Fresh (Created, Expires))
         then
            Error := To_Unbounded_String
              ("invalid created/expires signature parameters");
            return Signature_Invalid;
         end if;

         if Covers_Length
           and then not
             Stabbypossum_HTTP_Signature_Helpers.Content_Length_Consistent
               (Raw_Header     => Request_Header_Value
                  (Request, "content-length"),
                Parsed_Length  => Natural_Field
                  (Request, "content-length-value", Natural'Last),
                Buffered_Size  => Natural_Field
                  (Request, "binary-size", Natural'Last),
                Payload_Length => Natural_Field
                  (Request, "payload-length", Natural'Last))
         then
            Error := To_Unbounded_String
              ("signed content-length does not match received body framing");
            return Signature_Invalid;
         end if;
      end;

      declare
         Date_Header : constant String :=
           Request_Header_Value (Request, "date");
      begin
         if Require_Fresh and then not Signature_Date_Fresh (Date_Header) then
            Error := To_Unbounded_String
              ("signature date missing, malformed, or stale: "
               & Date_Header);
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.signature",
               Event   => "check-failed",
               Reason  => "stale-or-bad-date",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 2627,
               Site    => "xulf-9a3e7d5c-2f8b-4c60-9d1a-6e4b8f2c5a91",
               Extra   =>
                 Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
                 & Stabbypossum_Log.Field ("actor", Actor_ID)
                 & Stabbypossum_Log.Field
                   ("date", (if Date_Header = "" then "missing" else Date_Header))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "keyid,actor,date,retry");
            return Signature_Invalid;
         end if;
      end;

      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.signature",
         Event   => "check-begin",
         Reason  => "signature-check-begin",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 2400,
         Site    => "xulf-62919631-bfb4-5350-b8ab-4eb506c10af9",
         Extra   =>
           Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
           & Stabbypossum_Log.Field ("actor", Actor_ID)
           & Stabbypossum_Log.Field
             ("headers-present", Boolean'Image (Headers /= ""))
           & Stabbypossum_Log.Field
             ("signature-bytes", Integer (Signature'Length)),
         Required_Fields =>
           "keyid,actor,headers-present,signature-bytes");

      Key_Was_Cached :=
        not Fresh_Key
        and then Stabbypossum_Storage.Object_Exists (Config, Actor_ID);
      Status := Actor_Key_Request
        (Config, Fetch_UID, Actor_ID, Actor, Fresh_Key);
      if not Valid_Status (Status) and then Query_Pos > 0 then
         Status :=
           Actor_Key_Request
             (Config,
              Fetch_UID,
              Actor_ID (Actor_ID'First .. Query_Pos - 1),
              Actor,
              Fresh_Key);
      end if;

      if not Valid_Status (Status) then
         declare
            Fetch_Result : constant
              Stabbypossum_Inbound_Signature_Helpers.Actor_Key_Fetch_Result :=
                Stabbypossum_Inbound_Signature_Helpers
                  .Classify_Actor_Key_Fetch (Status);
            Is_Transient : constant Boolean :=
              Fetch_Result =
                Stabbypossum_Inbound_Signature_Helpers.Actor_Key_Transient;
         begin
            Error := To_Unbounded_String
              ("actor request error " & Actor_ID & " "
               & Integer'Image (Status));
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.signature",
               Event   => "failed",
               Reason  => "actor-fetch-failed",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 2418,
               Site    => "xulf-953acfde-f0ed-57df-9905-ec935234af9b",
               Extra   =>
                 Stabbypossum_Log.Field ("actor", Actor_ID)
                 & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
                 & Stabbypossum_Log.Field
                   ("status",
                    Ada.Strings.Fixed.Trim
                      (Integer'Image (Status), Ada.Strings.Left))
                 & Stabbypossum_Log.Field
                   ("retry", (if Is_Transient then "true" else "false")),
               Required_Fields => "actor,keyid,status,retry");
            return
              (if Is_Transient
               then Signature_Transient
               else Signature_Invalid);
         end;
      end if;

      declare
         Declared_Key_ID, Declared_Owner : Unbounded_String;
         Document_Actor_ID : constant String := String_Field (Actor, "id");
      begin
         Actor_Public_Key_Matching
           (Actor, Raw_Key_ID, Public_Key, Declared_Key_ID, Declared_Owner);
         if Public_Key = Null_Unbounded_String
           or else not Stabbypossum_Inbound_Signature_Helpers.Actor_Key_Metadata_Valid
           (Requested_Key_ID => Raw_Key_ID,
            Declared_Key_ID  => To_String (Declared_Key_ID),
            Declared_Owner   => To_String (Declared_Owner),
            Actor_ID         => Document_Actor_ID)
         then
            Error := To_Unbounded_String
              ("actor key ownership mismatch for " & Raw_Key_ID);
            Stabbypossum_Log.Debug_XULF
              (Context => "s2s.signature",
               Event   => "failed",
               Reason  => "actor-key-ownership-mismatch",
               File    => "src/activitypub/stabbypossum_s2s_http.adb",
               Line    => 2817,
               Site    => "xulf-5db7b8df-99da-44f5-a50d-b59e442f8fb5",
               Extra   =>
                 Stabbypossum_Log.Field ("actor-fetch-url", Actor_ID)
                 & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
                 & Stabbypossum_Log.Field
                   ("declared-keyid",
                    (if Declared_Key_ID = Null_Unbounded_String
                     then "(missing)"
                     else To_String (Declared_Key_ID)))
                 & Stabbypossum_Log.Field
                   ("declared-owner",
                    (if Declared_Owner = Null_Unbounded_String
                     then "(missing)"
                     else To_String (Declared_Owner)))
                 & Stabbypossum_Log.Field
                   ("document-actor",
                    (if Document_Actor_ID = ""
                     then "(missing)"
                     else Document_Actor_ID))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "actor-fetch-url,keyid,declared-keyid,declared-owner,"
                 & "document-actor,retry");
            if Key_Was_Cached then
               return Verify_With_Fresh_Key;
            end if;
            return Signature_Invalid;
         end if;

         Key_Owner := Declared_Owner;
      end;

      Signed :=
        To_Unbounded_String
          (Signature_String
             (Request, Headers, Created, Expires, Error));
      if Error /= Null_Unbounded_String then
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "failed",
            Reason  => "canonicalize-failed",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2439,
            Site    => "xulf-49f5f55c-e04e-5c60-8bb7-9c31e5712c8a",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor_ID)
              & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
              & Stabbypossum_Log.Field ("error", To_String (Error))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "actor,keyid,error,retry");
         return Signature_Invalid;
      end if;

      if not Verify_RSA_SHA256
        (To_String (Public_Key), To_String (Signed), Signature)
      then
         Error := To_Unbounded_String ("RSA verify error " & Actor_ID);
         Stabbypossum_Log.Debug_XULF
           (Context => "s2s.signature",
            Event   => "failed",
            Reason  => "rsa-verify-failed",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2451,
            Site    => "xulf-3c8e3eb8-d74a-5aea-bf14-42c0a81b6682",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor_ID)
              & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "actor,keyid,retry");
         if Key_Was_Cached then
            return Verify_With_Fresh_Key;
         end if;
         return Signature_Invalid;
      end if;

      Key_ID := Key_Owner;

      Stabbypossum_Log.Debug_XULF
        (Context => "s2s.signature",
         Event   => "ok",
         Reason  => "signature-verified",
         File    => "src/activitypub/stabbypossum_s2s_http.adb",
         Line    => 2456,
         Site    => "xulf-265c1440-b4b2-5954-a1e2-a73d3d32b85f",
         Extra   =>
           Stabbypossum_Log.Field ("actor", To_String (Key_Owner))
           & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
           & Stabbypossum_Log.Field ("key-owner", To_String (Key_Owner)),
         Required_Fields => "actor,keyid,key-owner");
      return Signature_Verified;
   exception
      when Failure : others =>
         Key_ID := To_Unbounded_String (Actor_ID);
         Error := To_Unbounded_String
           ("signature verification exception: "
            & Ada.Exceptions.Exception_Name (Failure));
         Stabbypossum_Log.Error_XULF
           (Context => "s2s.signature",
            Event   => "failed",
            Reason  => "verification-exception",
            File    => "src/activitypub/stabbypossum_s2s_http.adb",
            Line    => 2847,
            Site    => "xulf-0f5f7704-c119-4f9c-a136-b588090f35df",
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor_ID)
              & Stabbypossum_Log.Field ("keyid", Raw_Key_ID)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "actor,keyid,exception,retry");
         return Signature_Transient;
   end Verify_Signature_Unguarded;

   --  Verifying needs the signer's key, and when the signer is a dead
   --  instance the key fetch is the one request that must go out: the
   --  activity it signs is what raises the instance.
   function Verify_Signature
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Request : Stabbypossum_JSON.Value;
      Key_ID  : out Stabbypossum_Storage.Text;
      Error   : out Stabbypossum_Storage.Text;
      Require_Fresh : Boolean := True;
      Fetch_UID : String := "")
      return Signature_Verification_Result
   is
      Was_Bypassed : constant Boolean := Stabbypossum_Dead_Instances.Bypassed;
   begin
      Stabbypossum_Dead_Instances.Set_Bypass (True);
      return Result : constant Signature_Verification_Result :=
        Verify_Signature_Unguarded
          (Config, Request, Key_ID, Error, Require_Fresh, Fetch_UID)
      do
         --  A missing host that speaks is let in; its row stays until
         --  somebody removes it.
         Stabbypossum_Dead_Instances.Set_Bypass (Was_Bypassed);
      end return;
   exception
      when others =>
         Stabbypossum_Dead_Instances.Set_Bypass (Was_Bypassed);
         raise;
   end Verify_Signature;

   function Check_Signature
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Request : Stabbypossum_JSON.Value;
      Key_ID : out Stabbypossum_Storage.Text;
      Error  : out Stabbypossum_Storage.Text) return Boolean
   is
   begin
      return Verify_Signature
        (Config,
         Request,
         Key_ID,
         Error,
         Fetch_UID => To_String (User.UID)) =
        Signature_Verified;
   end Check_Signature;
end Stabbypossum_S2S_HTTP;
