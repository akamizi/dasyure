with Stabbypossum_HTTP_Request_Gate;

package body Stabbypossum_HTTP_Strict is
   function Gate_Decision
     (Request : Stabbypossum_HTTP_Request.Data)
      return Stabbypossum_HTTP_Strict_Helpers.Http_Gate_Decision
   is
   begin
      return Stabbypossum_HTTP_Request_Gate.Decide
        (Stabbypossum_HTTP_Request.Method (Request), Stabbypossum_HTTP_Request.Request_Target (Request),
         Stabbypossum_HTTP_Request.Header (Request));
   exception
      when others => return Stabbypossum_HTTP_Strict_Helpers.Reject_Malformed;
   end Gate_Decision;
end Stabbypossum_HTTP_Strict;
