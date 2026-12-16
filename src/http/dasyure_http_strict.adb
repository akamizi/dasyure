with Dasyure_HTTP_Request_Gate;

package body Dasyure_HTTP_Strict is
   function Gate_Decision
     (Request : Dasyure_HTTP_Request.Data)
      return Dasyure_HTTP_Strict_Helpers.Http_Gate_Decision
   is
   begin
      return Dasyure_HTTP_Request_Gate.Decide
        (Dasyure_HTTP_Request.Method (Request), Dasyure_HTTP_Request.Request_Target (Request),
         Dasyure_HTTP_Request.Header (Request));
   exception
      when others => return Dasyure_HTTP_Strict_Helpers.Reject_Malformed;
   end Gate_Decision;
end Dasyure_HTTP_Strict;
