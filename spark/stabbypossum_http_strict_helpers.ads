package Stabbypossum_HTTP_Strict_Helpers
  with SPARK_Mode
is
   pragma Pure;

   -- Pure decision layer for Stabbypossum_HTTP_Strict: a positive
   -- whitelist, not a blacklist of known-bad shapes. Everything the
   -- server is willing to accept is spelled out here; anything else is
   -- rejected, so it is provable that a request either matches the
   -- declared shape or is discarded, with nothing in between. Targets
   -- RFC 2616 (HTTP/1.1) strictly; RFC 1945 (HTTP/1.0) is simpler and
   -- less strict on every one of these points, so meeting this shape
   -- satisfies it too without a separate branch.
   --
   -- Framing_Clean (below) is this layer's answer to request framing
   -- ambiguity: AWS's own parser does NOT reject a request carrying more
   -- than one Content-Length header, or both Content-Length and
   -- Transfer-Encoding -- it silently keeps the *first* occurrence of a
   -- repeated header (confirmed by reading aws-containers-tables.adb's
   -- Get, called with its default N => 1) and ignores the rest. Which
   -- header the client wrote first is entirely attacker-controlled, so
   -- picking any one value to trust -- first, last, or otherwise -- is
   -- not a safe default: RFC 7230 SS3.3.3 requires treating such a
   -- request as invalid, not guessing which copy is authoritative.

   Max_URI_Length : constant := 4_096;
   Max_Header_Count : constant := 100;
   Max_Header_Bytes : constant := 4_096;

   function Has_Control_Char (S : String) return Boolean
     with
       Global => null,
       Post =>
         Has_Control_Char'Result =
           (for some I in S'Range =>
              Character'Pos (S (I)) < 32 or else Character'Pos (S (I)) = 127);

   function Request_Accepted
     (Method_Allowed : Boolean;
      URI_Length     : Natural;
      Has_Host       : Boolean;
      Header_Count   : Natural;
      Header_Bytes   : Natural;
      Headers_Clean  : Boolean;
      Framing_Clean  : Boolean) return Boolean
     with
       Global => null,
       Post =>
         Request_Accepted'Result =
           (Method_Allowed
            and then URI_Length <= Max_URI_Length
            and then Has_Host
            and then Header_Count <= Max_Header_Count
            and then Header_Bytes <= Max_Header_Bytes
            and then Headers_Clean
            and then Framing_Clean);

   -- Single choke point for what Stabbypossum_HTTP replies once a request
   -- has been classified: the one and only place this decision is made,
   -- so it is provable that a request failing Request_Accepted always
   -- yields Reject_Malformed, and a WebSocket upgrade attempt (which
   -- would otherwise fall through Request_Accepted's checks unnoticed,
   -- since it doesn't concern framing shape) always yields
   -- Reject_Websocket -- never silently Accept_Request by omission in
   -- the caller.
   type Http_Gate_Decision is (Accept_Request, Reject_Malformed, Reject_Websocket);

   function Classify
     (Method_Allowed       : Boolean;
      URI_Length            : Natural;
      Has_Host              : Boolean;
      Header_Count          : Natural;
      Header_Bytes          : Natural;
      Headers_Clean         : Boolean;
      Framing_Clean         : Boolean;
      Is_Websocket_Upgrade  : Boolean) return Http_Gate_Decision
     with
       Global => null,
       Post =>
         Classify'Result =
           (if not Request_Accepted
                 (Method_Allowed, URI_Length, Has_Host, Header_Count,
                  Header_Bytes, Headers_Clean, Framing_Clean)
            then Reject_Malformed
            elsif Is_Websocket_Upgrade
            then Reject_Websocket
            else Accept_Request);

end Stabbypossum_HTTP_Strict_Helpers;
