with Stabbypossum_HTTP_Request;

with Stabbypossum_HTTP_Strict_Helpers;

package Stabbypossum_HTTP_Strict is

   function Gate_Decision
     (Request : Stabbypossum_HTTP_Request.Data)
      return Stabbypossum_HTTP_Strict_Helpers.Http_Gate_Decision;
   -- Single choke point for the strict-shape gate: extracts every input
   -- Stabbypossum_HTTP_Strict_Helpers.Classify needs (method, request-target
   -- length, Host presence, header count/size, control characters,
   -- Content-Length/Transfer-Encoding framing ambiguity, and whether this
   -- is a WebSocket upgrade attempt -- which Stabbypossum does not
   -- implement) and hands them to the one proven decision function.
   -- Callers act on the result with a case statement, not their own
   -- if-chain: Reject_Malformed and Reject_Websocket both mean "reply
   -- 400 without dispatching further", proven by Classify's
   -- postcondition rather than by re-deriving the condition here.

end Stabbypossum_HTTP_Strict;
