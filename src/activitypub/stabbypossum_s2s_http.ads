with Native_HTTP_Client;
with Stabbypossum_JSON;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;
with Stabbypossum_Version;
with Stabbypossum_Inbound_Signature_Helpers;

package Stabbypossum_S2S_HTTP is
   subtype Signature_Verification_Result is
     Stabbypossum_Inbound_Signature_Helpers.Signature_Verification_Result;

   Signature_Verified : constant Signature_Verification_Result :=
     Stabbypossum_Inbound_Signature_Helpers.Signature_Verified;
   Signature_Invalid : constant Signature_Verification_Result :=
     Stabbypossum_Inbound_Signature_Helpers.Signature_Invalid;
   Signature_Transient : constant Signature_Verification_Result :=
     Stabbypossum_Inbound_Signature_Helpers.Signature_Transient;

   type HTTP_Result is record
      Status       : Integer := 0;
      Content_Type : Stabbypossum_Storage.Text;
      Link         : Stabbypossum_Storage.Text;
      Etag         : Stabbypossum_Storage.Text;
      Last_Modified : Stabbypossum_Storage.Text;
      Payload      : Stabbypossum_Storage.Text;
   end record;

   function Sign_Payload
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Method : String;
      URL    : String;
      Payload : String := "";
      Sync    : String := "") return Stabbypossum_JSON.Value;

   --  Explicit RFC 9421 opt-in. Signed_Request deliberately continues to use
   --  the deployed draft-Cavage profile until a peer capability says that the
   --  modern profile is accepted.
   function Sign_Payload_RFC9421
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Method : String;
      URL    : String;
      Payload : String := "";
      Sync    : String := "") return Stabbypossum_JSON.Value;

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
      Optional : Boolean := False) return HTTP_Result;

   --  A delivery: POST Payload to Inbox, signed RFC 9421 when the server
   --  behind it declares it (FEP-844e) and draft-cavage otherwise.  A 401
   --  or 403 to the newer signature is answered at once by the same
   --  delivery signed the older way, and the server gets that one until
   --  it is asked again.  Sync, when not empty, is sent and signed as
   --  the Collection-Synchronization header (FEP-8fcf).
   function Deliver
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Inbox   : String;
      Payload : String;
      Timeout : Duration := 0.0;
      Sync    : String := "") return HTTP_Result;

   function Webfinger_Request_Signed
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Query  : String;
      Actor  : out Stabbypossum_Storage.Text;
      UID    : out Stabbypossum_Storage.Text) return Integer;

   function Webfinger_Request
     (Config : Stabbypossum_Server_Config.Server_Config;
      Query  : String;
      Actor  : out Stabbypossum_Storage.Text;
      UID    : out Stabbypossum_Storage.Text) return Integer;

   function ActivityPub_Request
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      URL     : String;
      Data    : out Stabbypossum_JSON.Value) return Integer;

   --  The same, and Garbage when a 2xx brought a body that is not an
   --  ActivityPub document.
   function ActivityPub_Request
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      URL     : String;
      Data    : out Stabbypossum_JSON.Value;
      Garbage : out Boolean;
      --  A request we can do without: garbage in its answer is logged
      --  at debug, not as a warning.
      Optional : Boolean := False) return Integer;

   function Plain_Post_JSON
     (URL     : String;
      Payload : String;
      Timeout : Duration := 0.0) return HTTP_Result;

   function Plain_Post_Form
     (URL        : String;
      Payload    : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result;

   function Plain_Post_Text
     (URL        : String;
      Payload    : String;
      Bearer     : String := "";
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result;

   function Plain_Head_HTML
     (URL        : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result;

   function Plain_Get_HTML
     (URL        : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result;

   function Plain_Get_JSON
     (URL        : String;
      User_Agent : String := Stabbypossum_Version.Product_Token;
      Timeout    : Duration := 0.0) return HTTP_Result;

   function Plain_Get_RSS
     (URL     : String;
      Etag    : String := "";
      Timeout : Duration := 0.0) return HTTP_Result;

   function Plain_Get_Feed
     (URL           : String;
      Etag          : String := "";
      Last_Modified : String := "";
      Timeout       : Duration := 0.0) return HTTP_Result;

   --  Fetch feed response headers, then lend the live bounded connection to
   --  Process.  Process must consume only the representation body and must
   --  not retain the connection; this procedure always closes it.
   procedure Plain_Stream_Feed
     (URL            : String;
      Result         : out HTTP_Result;
      Process_Called : out Boolean;
      Process        : not null access procedure
        (Connection   : aliased in out Native_HTTP_Client.Stream;
         Content_Type : String);
      Etag           : String := "";
      Last_Modified  : String := "";
      Timeout        : Duration := 0.0);

   function Plain_Get_Remote_Emoji
     (URL     : String;
      Timeout : Duration := 0.0) return HTTP_Result;

   --  An image for a feed account or post (doc/feed-actors.md): JPEG,
   --  PNG, GIF, WebP, AVIF or ICO, at most Max_Bytes; Status 0 and no Payload
   --  when it is anything else.
   function Plain_Get_Image
     (URL       : String;
      Max_Bytes : Positive;
      Timeout   : Duration := 0.0) return HTTP_Result;

   function Actor_Get_Collections
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : Stabbypossum_JSON.Value;
      Throttle : Boolean := False)
      return Stabbypossum_JSON.Value;

   --  Fresh: past the cache, as when the cached key no longer verifies.
   --  Counts: ask the actor's three collections for its counts before
   --  returning.  False for a key a signature waits on: the counts are
   --  asked by the actor-refresh queue instead (an outbox can take
   --  seconds, and the peer's POST waited on it).
   function Actor_Request
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Data   : out Stabbypossum_JSON.Value;
      Fresh  : Boolean := False;
      Counts : Boolean := True) return Integer;

   function Actor_Request_Unsigned
     (Config : Stabbypossum_Server_Config.Server_Config;
      Actor  : String;
      Data   : out Stabbypossum_JSON.Value;
      Fresh  : Boolean := False;
      Counts : Boolean := True) return Integer;

   function Get_Actor_Inbox
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Shared : Boolean := True) return String;

   function Check_Signature
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Request : Stabbypossum_JSON.Value;
      Key_ID : out Stabbypossum_Storage.Text;
      Error  : out Stabbypossum_Storage.Text) return Boolean;

   function Verify_Signature
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Request : Stabbypossum_JSON.Value;
      Key_ID  : out Stabbypossum_Storage.Text;
      Error   : out Stabbypossum_Storage.Text;
      Require_Fresh : Boolean := True;
      Fetch_UID : String := "")
      return Signature_Verification_Result;
end Stabbypossum_S2S_HTTP;
